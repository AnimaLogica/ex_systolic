defmodule ExSystolic.Incremental.ScalingTest do
  @moduledoc false
  # Work is measured in reductions, not time, so results do not depend on the host.
  use ExUnit.Case, async: true

  alias ExSystolic.Incremental
  alias ExSystolic.Incremental.Trace
  alias ExSystolic.Space.Graph

  defmodule PassPE do
    @moduledoc false
    @behaviour ExSystolic.IncrementalPE
    @impl true
    def init(_opts), do: nil
    @impl true
    def ports,
      do: [%{name: :in, dir: :in, kind: :latest}, %{name: :out, dir: :out, kind: :latest}]

    @impl true
    def update(state, %{in: value}, _ctx), do: {:ok, state, %{out: value}}
  end

  defp edge(from, to), do: %{from: {from, :out}, to: {to, :in}, latency: 1}

  defp pairs(count) do
    ids = Enum.to_list(1..count)

    Graph.new(
      nodes: Enum.flat_map(ids, &[{:x, &1}, {:y, &1}]),
      inputs: Enum.map(ids, &{{:x, &1}, :in}),
      edges: Enum.map(ids, &edge({:x, &1}, {:y, &1}))
    )
  end

  defp fan_out(count) do
    Graph.new(
      nodes: Enum.to_list(0..count),
      inputs: [{0, :in}],
      edges: Enum.map(1..count, &edge(0, &1))
    )
  end

  defp new(graph), do: Incremental.new(graph, Map.new(Graph.nodes(graph), &{&1, PassPE}))

  defp batch(node),
    do: %{epoch: 1, updates: [%{type: :latest, node: node, port: :in, revision: 1, value: 1}]}

  defp reductions(fun) do
    {:reductions, before} = Process.info(self(), :reductions)
    result = fun.()
    {:reductions, later} = Process.info(self(), :reductions)
    {later - before, result}
  end

  test "the cost of a small update does not grow with the graph" do
    [small, large] =
      for count <- [250, 2_000] do
        {:ok, engine} = new(pairs(count))

        {work, {:ok, _engine, report}} =
          reductions(fn -> Incremental.run_epoch(engine, batch({:x, count})) end)

        assert report.evaluated == [{:x, count}, {:y, count}]
        work
      end

    assert large < small * 2
  end

  test "a wide fan-out epoch grows roughly with the number of nodes" do
    [small, large] =
      for count <- [250, 2_000] do
        {:ok, engine} = new(fan_out(count))

        {work, {:ok, _engine, report}} =
          reductions(fn -> Incremental.run_epoch(engine, batch(0)) end)

        assert report.evaluated == Enum.to_list(0..count)
        work
      end

    assert large < small * 16
  end

  for mode <- [:full, {:bounded, 100_000}] do
    test "recording in a #{inspect(mode)} trace does not copy earlier events" do
      [small, large] =
        for count <- [500, 4_000] do
          event = struct(Trace.Event)

          {work, trace} =
            reductions(fn ->
              Enum.reduce(1..count, Trace.new(unquote(mode)), fn _, trace ->
                Trace.record(trace, event)
              end)
            end)

          assert length(Trace.events(trace)) == count
          work
        end

      assert large < small * 16
    end
  end

  test "building a graph grows roughly with the number of nodes" do
    [small, large] =
      for count <- [500, 4_000] do
        {work, graph} =
          reductions(fn ->
            graph = Enum.reduce(0..count, Graph.new(), &Graph.add_node(&2, &1))
            graph = Enum.reduce(1..count, graph, &Graph.connect(&2, {&1 - 1, :out}, {&1, :in}))
            Enum.reduce(1..count, graph, &Graph.add_input(&2, &1, :price))
          end)

        assert length(Graph.edges(graph)) == count
        assert length(Graph.inputs(graph)) == count
        work
      end

    assert large < small * 16
  end

  test "building an engine grows roughly with the number of nodes" do
    [small, large] =
      for count <- [250, 2_000] do
        graph = pairs(count)
        {work, {:ok, _engine}} = reductions(fn -> new(graph) end)
        work
      end

    assert large < small * 16
  end
end
