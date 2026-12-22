defmodule ExSystolic.IncrementalPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ExSystolic.Incremental
  alias ExSystolic.Space.Graph

  defmodule AddPE do
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: 0

    @impl true
    def ports do
      [
        %{name: :left, dir: :in, kind: :latest, required: false},
        %{name: :right, dir: :in, kind: :latest, required: false},
        %{name: :seed, dir: :in, kind: :latest, required: false},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end

    @impl true
    def update(_state, inputs, _ctx) do
      total =
        [:left, :right, :seed]
        |> Enum.map(&Map.get(inputs, &1, 0))
        |> Enum.sum()

      {:ok, total, %{out: total}}
    end
  end

  defp build_graph(n) when n >= 2 do
    nodes = Enum.map(0..(n - 1), &:"n#{&1}")

    graph =
      Enum.reduce(nodes, Graph.new(), fn id, acc ->
        acc |> Graph.add_node(id) |> Graph.add_input(id, :seed)
      end)

    graph =
      Enum.reduce(1..(n - 1), graph, fn i, acc ->
        from = :"n#{i - 1}"
        to = :"n#{i}"
        port = if rem(i, 2) == 0, do: :left, else: :right
        Graph.connect(acc, {from, :out}, {to, port})
      end)

    {graph, nodes}
  end

  defp pes(nodes), do: Map.new(nodes, &{&1, AddPE})

  defp full_recalc(nodes, seeds) do
    Enum.reduce(nodes, %{}, fn id, acc ->
      idx = id |> Atom.to_string() |> String.trim_leading("n") |> String.to_integer()
      seed = Map.get(seeds, id, 0)

      upstream =
        if idx == 0 do
          0
        else
          Map.fetch!(acc, :"n#{idx - 1}")
        end

      Map.put(acc, id, seed + upstream)
    end)
  end

  property "incremental results equal full recalculation" do
    check all(
            n <- integer(2..6),
            seed_values <- list_of(integer(-5..5), length: n)
          ) do
      {graph, nodes} = build_graph(n)
      seeds = nodes |> Enum.zip(seed_values) |> Map.new()
      {:ok, engine} = Incremental.new(graph, pes(nodes), trace: :full)

      updates =
        nodes
        |> Enum.map(fn id ->
          %{type: :latest, node: id, port: :seed, revision: 1, value: Map.fetch!(seeds, id)}
        end)

      {:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 1, updates: updates})
      expected = full_recalc(nodes, seeds)

      Enum.each(nodes, fn id ->
        {:ok, outs} = Incremental.node_outputs(engine, id)
        assert outs.out == expected[id]
      end)

      assert report.evaluated == Enum.uniq(report.evaluated)
      assert length(report.evaluated) == length(Enum.uniq(report.evaluated))
    end
  end

  property "replay yields identical outputs and traces" do
    check all(
            n <- integer(2..5),
            first <- list_of(integer(-3..3), length: n),
            second <- list_of(integer(-3..3), length: n)
          ) do
      {graph, nodes} = build_graph(n)

      run = fn seed_values ->
        seeds = nodes |> Enum.zip(seed_values) |> Map.new()
        {:ok, engine} = Incremental.new(graph, pes(nodes), trace: :full)

        updates1 =
          Enum.map(nodes, fn id ->
            %{type: :latest, node: id, port: :seed, revision: 1, value: Map.fetch!(seeds, id)}
          end)

        {:ok, engine, _} = Incremental.run_epoch(engine, %{epoch: 1, updates: updates1})
        engine
      end

      a = run.(first)
      {:ok, a2} = Incremental.new(graph, pes(nodes), trace: :full)

      updates =
        nodes
        |> Enum.zip(first)
        |> Enum.map(fn {id, value} ->
          %{type: :latest, node: id, port: :seed, revision: 1, value: value}
        end)

      {:ok, a2, _} = Incremental.run_epoch(a2, %{epoch: 1, updates: updates})

      updates2 =
        nodes
        |> Enum.zip(second)
        |> Enum.map(fn {id, value} ->
          %{type: :latest, node: id, port: :seed, revision: 2, value: value}
        end)

      {:ok, a, _} = Incremental.run_epoch(a, %{epoch: 2, updates: updates2})
      {:ok, a2, _} = Incremental.run_epoch(a2, %{epoch: 2, updates: updates2})

      Enum.each(nodes, fn id ->
        assert Incremental.node_outputs(a, id) == Incremental.node_outputs(a2, id)
      end)

      assert Incremental.Trace.logical_events(a.trace) ==
               Incremental.Trace.logical_events(a2.trace)
    end
  end
end
