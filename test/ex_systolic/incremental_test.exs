defmodule ExSystolic.IncrementalTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Incremental
  alias ExSystolic.Incremental.Trace
  alias ExSystolic.PE.MAC
  alias ExSystolic.Space.Graph

  defmodule DoublePE do
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: 0

    @impl true
    def ports do
      [
        %{name: :in, dir: :in, kind: :latest, required: true},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end

    @impl true
    def update(_state, %{in: value}, _ctx), do: {:ok, value * 2, %{out: value * 2}}
  end

  defmodule HoldPE do
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: %{runs: 0, last: nil}

    @impl true
    def ports do
      [
        %{name: :in, dir: :in, kind: :latest, required: true},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end

    @impl true
    def update(state, %{in: value}, _ctx) do
      {:ok, %{runs: state.runs + 1, last: value}, %{out: value}}
    end
  end

  defmodule CountPE do
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: 0

    @impl true
    def ports do
      [
        %{name: :events, dir: :in, kind: :events, required: true},
        %{name: :total, dir: :out, kind: :latest}
      ]
    end

    @impl true
    def update(state, %{events: events}, _ctx) do
      total = state + Enum.sum(events)
      {:ok, total, %{total: total}}
    end
  end

  defmodule EchoEventsPE do
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: []

    @impl true
    def ports do
      [
        %{name: :in, dir: :in, kind: :events, required: true},
        %{name: :out, dir: :out, kind: :events}
      ]
    end

    @impl true
    def update(state, %{in: events}, _ctx), do: {:ok, state ++ events, %{out: events}}
  end

  defmodule SilentPE do
    # Keeps its events and passes none on.
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: []

    @impl true
    def ports do
      [%{name: :in, dir: :in, kind: :events}, %{name: :out, dir: :out, kind: :events}]
    end

    @impl true
    def update(state, %{in: events}, _ctx), do: {:ok, state ++ events, %{out: []}}
  end

  defmodule ConstPE do
    @behaviour ExSystolic.IncrementalPE
    def init(_), do: nil

    def ports do
      [
        %{name: :in, dir: :in, kind: :latest, required: true},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end

    def update(_s, %{in: v}, _c), do: {:ok, v, %{out: v}}
  end

  defmodule GatePE do
    @behaviour ExSystolic.IncrementalPE
    def init(_), do: []

    def ports do
      [
        %{name: :gate, dir: :in, kind: :latest, required: true},
        %{name: :events, dir: :in, kind: :events, required: true},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end

    def update(_state, %{gate: gate, events: events}, _ctx) do
      {:ok, events, %{out: {gate, events}}}
    end
  end

  defmodule FailPE do
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: :ok

    @impl true
    def ports do
      [
        %{name: :in, dir: :in, kind: :latest, required: true},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end

    @impl true
    def update(_state, %{in: :boom}, _ctx), do: {:error, :boom}
    def update(_state, %{in: value}, _ctx), do: {:ok, value, %{out: value}}
  end

  defp chain do
    Graph.new()
    |> Graph.add_node(:a)
    |> Graph.add_node(:b)
    |> Graph.add_input(:a, :in)
    |> Graph.connect({:a, :out}, {:b, :in})
  end

  defp latest(node, port, revision, value) do
    %{type: :latest, node: node, port: port, revision: revision, value: value}
  end

  defp event(node, port, seq, value) do
    %{type: :event, node: node, port: port, seq: seq, value: value}
  end

  test "rejects clocked PE modules" do
    graph = Graph.new() |> Graph.add_node(:mac) |> Graph.add_input(:mac, :west)
    assert {:error, error} = Incremental.new(graph, %{mac: MAC})
    assert error.reason == :invalid_pe
  end

  test "rejects latency other than 1" do
    graph =
      Graph.new()
      |> Graph.add_node(:a)
      |> Graph.add_node(:b)
      |> Graph.add_input(:a, :in)
      |> Graph.connect({:a, :out}, {:b, :in}, latency: 2)

    assert {:error, error} = Incremental.new(graph, %{a: DoublePE, b: HoldPE})
    assert error.reason == :invalid_latency
  end

  test "evaluates a chain and suppresses unchanged latest outputs" do
    {:ok, engine} = Incremental.new(chain(), %{a: HoldPE, b: HoldPE})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [latest(:a, :in, 1, 4)]})

    assert report.evaluated == [:a, :b]

    assert {:ok, 4} =
             Incremental.node_outputs(engine, :b) |> then(fn {:ok, outs} -> {:ok, outs.out} end)

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 2, updates: [latest(:a, :in, 2, 4)]})

    assert report.evaluated == [:a]
    assert report.suppressed == [{:a, :out}]
    {:ok, state} = Incremental.node_state(engine, :a)
    assert state.runs == 2
  end

  test "waiting nodes keep undelivered events" do
    graph =
      Graph.new()
      |> Graph.add_node(:src)
      |> Graph.add_node(:dst)
      |> Graph.add_input(:src, :in)
      |> Graph.add_input(:dst, :events)
      |> Graph.connect({:src, :out}, {:dst, :gate})

    {:ok, engine} = Incremental.new(graph, %{src: ConstPE, dst: GatePE})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [event(:dst, :events, 1, 3)]})

    assert report.waiting == [:dst]
    assert report.evaluated == []

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 2, updates: [latest(:src, :in, 1, 1)]})

    assert report.evaluated == [:src, :dst]
    {:ok, outs} = Incremental.node_outputs(engine, :dst)
    assert outs.out == {1, [3]}
  end

  test "identical events are never suppressed" do
    graph =
      Graph.new()
      |> Graph.add_node(:src)
      |> Graph.add_node(:dst)
      |> Graph.add_input(:src, :in)
      |> Graph.connect({:src, :out}, {:dst, :in})

    {:ok, engine} = Incremental.new(graph, %{src: EchoEventsPE, dst: EchoEventsPE})

    {:ok, engine, _} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [event(:src, :in, 1, 200)]})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 2, updates: [event(:src, :in, 2, 200)]})

    assert report.evaluated == [:src, :dst]
    {:ok, state} = Incremental.node_state(engine, :dst)
    assert state == [200, 200]
  end

  test "an events output of [] does not reach the next node" do
    graph =
      Graph.new()
      |> Graph.add_node(:src)
      |> Graph.add_node(:dst)
      |> Graph.add_input(:src, :in)
      |> Graph.connect({:src, :out}, {:dst, :in})

    {:ok, engine} = Incremental.new(graph, %{src: SilentPE, dst: EchoEventsPE})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [event(:src, :in, 1, 200)]})

    assert report.evaluated == [:src]
    assert Incremental.node_state(engine, :src) == {:ok, [200]}
    assert Incremental.node_state(engine, :dst) == {:ok, []}
  end

  test "stale latest revisions and duplicate events are ignored" do
    {:ok, engine} = Incremental.new(chain(), %{a: HoldPE, b: HoldPE})

    {:ok, engine, _} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [latest(:a, :in, 2, 5)]})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 2, updates: [latest(:a, :in, 2, 9)]})

    assert report.ignored == [%{reason: :stale, node: :a, port: :in, revision: 2}]
    {:ok, outs} = Incremental.node_outputs(engine, :a)
    assert outs.out == 5

    graph =
      Graph.new()
      |> Graph.add_node(:c)
      |> Graph.add_input(:c, :events)

    {:ok, engine} = Incremental.new(graph, %{c: CountPE})

    {:ok, engine, _} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [event(:c, :events, 1, 2)]})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 2, updates: [event(:c, :events, 1, 2)]})

    assert report.ignored == [%{reason: :duplicate, node: :c, port: :events, seq: 1}]
    {:ok, 2} = Incremental.node_state(engine, :c)
  end

  test "event gaps reject the batch and leave prior state usable" do
    graph = Graph.new() |> Graph.add_node(:c) |> Graph.add_input(:c, :events)
    {:ok, engine} = Incremental.new(graph, %{c: CountPE})

    {:ok, engine, _} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [event(:c, :events, 1, 2)]})

    assert {:error, error} =
             Incremental.run_epoch(engine, %{epoch: 2, updates: [event(:c, :events, 3, 2)]})

    assert error.reason == :event_gap
    {:ok, 2} = Incremental.node_state(engine, :c)
  end

  test "PE failure abandons the epoch" do
    graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :in)
    {:ok, engine} = Incremental.new(graph, %{a: FailPE})

    {:ok, engine, _} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [latest(:a, :in, 1, 1)]})

    assert {:error, error} =
             Incremental.run_epoch(engine, %{epoch: 2, updates: [latest(:a, :in, 2, :boom)]})

    assert error.reason == :pe_error
    {:ok, 1} = Incremental.node_state(engine, :a)
  end

  test "stale epochs are rejected" do
    {:ok, engine} = Incremental.new(chain(), %{a: HoldPE, b: HoldPE})

    {:ok, engine, _} =
      Incremental.run_epoch(engine, %{epoch: 2, updates: [latest(:a, :in, 1, 1)]})

    assert {:error, error} =
             Incremental.run_epoch(engine, %{epoch: 2, updates: [latest(:a, :in, 2, 2)]})

    assert error.reason == :stale_epoch
  end

  test "bounded traces retain only the last N events" do
    {:ok, engine} = Incremental.new(chain(), %{a: HoldPE, b: HoldPE}, trace: {:bounded, 3})

    engine =
      Enum.reduce(1..5, engine, fn epoch, acc ->
        {:ok, next, _} =
          Incremental.run_epoch(acc, %{epoch: epoch, updates: [latest(:a, :in, epoch, epoch)]})

        next
      end)

    recorded = engine.trace |> Trace.events() |> Enum.map(&{&1.epoch, &1.node})
    assert recorded == [{4, :b}, {5, :a}, {5, :b}]
  end

  test "bounded traces keep memory from growing with epoch count" do
    run = fn epochs ->
      {:ok, engine} = Incremental.new(chain(), %{a: HoldPE, b: HoldPE}, trace: {:bounded, 4})

      Enum.reduce(1..epochs, engine, fn epoch, acc ->
        {:ok, next, _} =
          Incremental.run_epoch(acc, %{epoch: epoch, updates: [latest(:a, :in, epoch, epoch)]})

        next
      end)
    end

    small = run.(8)
    large = run.(40)

    assert length(Trace.events(small.trace)) == 4
    assert length(Trace.events(large.trace)) == 4

    small_bytes = :erlang.external_size(small.trace)
    large_bytes = :erlang.external_size(large.trace)
    assert large_bytes <= small_bytes * 2
  end

  test "telemetry emits one event per committed epoch" do
    parent = self()
    handler = "incremental-epoch-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler,
        [:ex_systolic, :incremental, :epoch],
        fn event, measurements, metadata, _ ->
          send(parent, {:telemetry, event, measurements, metadata})
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    {:ok, engine} = Incremental.new(chain(), %{a: HoldPE, b: HoldPE})

    {:ok, _engine, _} =
      Incremental.run_epoch(engine, %{epoch: 42_001, updates: [latest(:a, :in, 1, 1)]})

    assert_receive {:telemetry, [:ex_systolic, :incremental, :epoch], measurements,
                    %{epoch: 42_001}}

    assert measurements.evaluated == 2
    assert measurements.skipped == 0
    assert measurements.duration > 0
    refute_receive {:telemetry, [:ex_systolic, :incremental, :epoch], _, %{epoch: 42_001}}
  end

  test "replay from a checkpoint matches a clean run" do
    {:ok, engine} = Incremental.new(chain(), %{a: HoldPE, b: HoldPE}, trace: :full)

    {:ok, engine, _} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [latest(:a, :in, 1, 3)]})

    checkpoint = engine

    {:ok, replayed, _} =
      Incremental.run_epoch(checkpoint, %{epoch: 2, updates: [latest(:a, :in, 2, 8)]})

    {:ok, fresh} = Incremental.new(chain(), %{a: HoldPE, b: HoldPE}, trace: :full)

    {:ok, fresh, _} =
      Incremental.run_epoch(fresh, %{epoch: 1, updates: [latest(:a, :in, 1, 3)]})

    {:ok, fresh, _} =
      Incremental.run_epoch(fresh, %{epoch: 2, updates: [latest(:a, :in, 2, 8)]})

    assert Incremental.node_outputs(replayed, :b) == Incremental.node_outputs(fresh, :b)

    assert Trace.logical_events(replayed.trace) ==
             Trace.logical_events(fresh.trace)
  end
end
