defmodule ExSystolic.Incremental.TraceTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Incremental
  alias ExSystolic.Incremental.Trace
  alias ExSystolic.Space.Graph

  defmodule FunPE do
    @moduledoc false
    @behaviour ExSystolic.IncrementalPE
    @impl true
    def init(_opts), do: nil
    @impl true
    def ports(opts), do: opts[:ports]
    @impl true
    def update(state, inputs, _ctx), do: {:ok, state, out(state, inputs)}

    defp out(_state, %{outputs: outputs}), do: outputs
    defp out(_state, _inputs), do: %{}
  end

  defp latest(node, port, revision, value),
    do: %{type: :latest, node: node, port: port, revision: revision, value: value}

  defp event(node, port, seq, value),
    do: %{type: :event, node: node, port: port, seq: seq, value: value}

  defp run!(engine, epoch, updates) do
    {:ok, next, report} = Incremental.run_epoch(engine, %{epoch: epoch, updates: updates})
    {next, report}
  end

  defp events_of(engine, node), do: Enum.filter(Trace.events(engine.trace), &(&1.node == node))

  test "unknown trace modes raise" do
    assert_raise ArgumentError, "unknown trace mode :sampled", fn -> Trace.new(:sampled) end
  end

  describe "output order" do
    for count <- [5, 40] do
      test "changed and suppressed follow the declaration with #{count} ports" do
        # Atoms are created in one order and declared in the reverse order, so
        # neither map order nor alphabetical order matches the declaration.
        created = for i <- 1..unquote(count), do: String.to_atom("order_#{unquote(count)}_#{i}")
        declared = Enum.reverse(created)

        ports = [
          %{name: :outputs, dir: :in, kind: :latest}
          | Enum.map(declared, &%{name: &1, dir: :out, kind: :latest})
        ]

        graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :outputs)
        {:ok, engine} = Incremental.new(graph, %{a: {FunPE, ports: ports}}, trace: :full)
        outputs = Map.new(declared, &{&1, 1})

        {engine, _} = run!(engine, 1, [latest(:a, :outputs, 1, outputs)])
        {engine, report} = run!(engine, 2, [latest(:a, :outputs, 2, outputs)])

        [first, second] = Trace.events(engine.trace)
        assert first.changed == declared
        assert first.suppressed == []
        assert second.changed == []
        assert second.suppressed == declared
        assert report.suppressed == Enum.map(declared, &{:a, &1})
      end
    end
  end

  describe "provenance and versions" do
    defp join do
      graph =
        Graph.new()
        |> Graph.add_node(:join)
        |> Graph.add_input(:join, :y)
        |> Graph.add_input(:join, :x)
        |> Graph.add_input(:join, :e)

      ports = [
        %{name: :y, dir: :in, kind: :latest},
        %{name: :x, dir: :in, kind: :latest},
        %{name: :e, dir: :in, kind: :events, required: false}
      ]

      {:ok, engine} = Incremental.new(graph, %{join: {FunPE, ports: ports}}, trace: :full)
      engine
    end

    test "provenance lists only the inputs that caused the evaluation" do
      {engine, _} =
        run!(join(), 1, [latest(:join, :x, 1, 1), latest(:join, :y, 1, 1), event(:join, :e, 1, 1)])

      {engine, _} = run!(engine, 2, [latest(:join, :x, 7, 5)])
      [first, second] = Trace.events(engine.trace)

      assert first.provenance == [y: 1, x: 1, e: 1]
      assert second.provenance == [x: 7]
      assert second.input_versions == %{x: 7, y: 1, e: 1}
    end

    test "a waiting node keeps the causes until it is evaluated" do
      {engine, report} = run!(join(), 1, [latest(:join, :x, 1, 1)])
      assert report.waiting == [:join]
      {engine, report} = run!(engine, 2, [event(:join, :e, 1, :kept)])
      assert report.waiting == [:join]
      {engine, _} = run!(engine, 3, [latest(:join, :y, 4, 1)])

      assert [%Trace.Event{epoch: 3, provenance: [y: 4, x: 1, e: 1]}] = Trace.events(engine.trace)
    end

    test "ignored updates are not causes" do
      {engine, _} = run!(join(), 1, [latest(:join, :x, 1, 1), latest(:join, :y, 1, 1)])

      {engine, _} = run!(engine, 2, [latest(:join, :x, 1, 9), latest(:join, :y, 2, 2)])
      assert List.last(Trace.events(engine.trace)).provenance == [y: 2]
    end

    test "internal edges carry the version of the source port" do
      graph =
        Graph.new()
        |> Graph.add_node(:src)
        |> Graph.add_node(:dst)
        |> Graph.add_input(:src, :outputs)
        |> Graph.connect({:src, :value}, {:dst, :value})
        |> Graph.connect({:src, :events}, {:dst, :events})

      pes = %{
        src:
          {FunPE,
           ports: [
             %{name: :outputs, dir: :in, kind: :latest},
             %{name: :value, dir: :out, kind: :latest},
             %{name: :events, dir: :out, kind: :events}
           ]},
        dst:
          {FunPE,
           ports: [
             %{name: :value, dir: :in, kind: :latest, required: false},
             %{name: :events, dir: :in, kind: :events, required: false}
           ]}
      }

      {:ok, engine} = Incremental.new(graph, pes, trace: :full)
      {engine, _} = run!(engine, 1, [latest(:src, :outputs, 1, %{value: 1, events: [:a, :b]})])
      {engine, _} = run!(engine, 2, [latest(:src, :outputs, 2, %{value: 2, events: []})])
      {engine, _} = run!(engine, 3, [latest(:src, :outputs, 3, %{value: 2, events: [:c]})])

      assert Enum.map(events_of(engine, :src), & &1.output_versions) == [
               %{value: 1, events: 1},
               %{value: 2, events: 1},
               %{value: 2, events: 2}
             ]

      assert Enum.map(events_of(engine, :dst), &{&1.input_versions, &1.provenance}) == [
               {%{value: 1, events: 1}, [value: 1, events: 1]},
               {%{value: 2, events: 1}, [value: 2]},
               {%{value: 2, events: 2}, [events: 2]}
             ]
    end
  end
end
