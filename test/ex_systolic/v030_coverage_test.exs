defmodule ExSystolic.V030CoverageTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Incremental
  alias ExSystolic.Incremental.Error
  alias ExSystolic.Incremental.Trace
  alias ExSystolic.IncrementalPE
  alias ExSystolic.Space.Graph

  defmodule Ports1PE do
    @behaviour IncrementalPE
    def init(opts), do: Keyword.get(opts, :seed, 0)
    def ports(opts), do: Keyword.get(opts, :ports, default_ports())
    def update(state, %{in: value}, _ctx), do: {:ok, state + value, %{out: value}}
    def compare(:out, a, b), do: a == b

    defp default_ports do
      [
        %{name: :in, dir: :in, kind: :latest, required: true},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end
  end

  defmodule RaisePE do
    @behaviour IncrementalPE
    def init(_), do: 0

    def ports do
      [
        %{name: :in, dir: :in, kind: :latest, required: true},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end

    def update(_state, %{in: :raise}, _ctx), do: raise("boom")
    def update(_state, %{in: :bad}, _ctx), do: :nope
    def update(state, %{in: value}, _ctx), do: {:ok, state + value, %{out: value}}
  end

  defmodule EventSinkPE do
    @behaviour IncrementalPE
    def init(_), do: []

    def ports do
      [
        %{name: :in, dir: :in, kind: :events, required: false},
        %{name: :out, dir: :out, kind: :events}
      ]
    end

    def update(state, %{in: events}, _ctx), do: {:ok, state ++ events, %{out: []}}
  end

  defmodule LatestSinkPE do
    @behaviour IncrementalPE
    def init(_), do: nil

    def ports do
      [
        %{name: :in, dir: :in, kind: :latest, required: false},
        %{name: :out, dir: :out, kind: :latest}
      ]
    end

    def update(_state, inputs, _ctx) do
      value = Map.get(inputs, :in)
      {:ok, value, %{out: value}}
    end
  end

  test "error messages include and omit the node" do
    assert Exception.message(Error.new(:stale_epoch, details: 1)) =~ "stale_epoch"
    assert Exception.message(Error.new(:pe_error, node: :a, details: :boom)) =~ ":a"
  end

  test "IncrementalPE helpers cover ports/1, compare, and missing ports" do
    refute IncrementalPE.implemented_by?(NotAModule)
    assert IncrementalPE.implemented_by?(Ports1PE)
    assert IncrementalPE.equal?(Ports1PE, :out, 1, 1)
    refute IncrementalPE.equal?(RaisePE, :out, 1, 2)
    assert {:ok, spec} = IncrementalPE.fetch_port(Ports1PE, :in)
    assert spec.kind == :latest
    assert :error = IncrementalPE.fetch_port(Ports1PE, :missing)
    assert [%{name: :custom}] = IncrementalPE.port_list(Ports1PE, ports: [%{name: :custom}])
  end

  test "unknown trace modes raise" do
    assert_raise ArgumentError, ~r/unknown trace mode/, fn ->
      Trace.new(:sampled)
    end
  end

  test "graph helpers, validate!, and cycle errors" do
    graph =
      Graph.new()
      |> Graph.add_node(:a)
      |> Graph.add_node(:b)
      |> Graph.add_input(:a, :in)
      |> Graph.connect({:a, :out}, {:b, :in})

    assert {:ok, :a} = Graph.normalize(:a)
    assert :in in Graph.ports(:a, graph)
    assert Graph.links(graph, :all) == Graph.all_links(graph)
    assert Graph.links(graph, :west_to_east) == []
    assert Graph.validate!(graph) == graph
    assert :ok = Graph.validate_pes(graph, %{a: Ports1PE, b: Ports1PE})

    cyclic =
      Graph.new()
      |> Graph.add_node(:a)
      |> Graph.add_node(:b)
      |> Graph.connect({:a, :out}, {:b, :in})
      |> Graph.connect({:b, :out}, {:a, :in})

    assert_raise ArgumentError, ~r/cycle/, fn -> Graph.topological_order(cyclic) end
    assert_raise ArgumentError, ~r/invalid graph/, fn -> Graph.validate!(cyclic) end

    broken = %{graph | edges: [%{from: {:missing, :out}, to: {:b, :in}, latency: 1}]}
    assert {:error, errors} = Graph.validate(broken)
    assert Enum.any?(errors, &match?({:unknown_node, :missing}, &1))

    bad_latency = %{graph | edges: [%{from: {:a, :out}, to: {:b, :in}, latency: 0}]}
    assert {:error, latency_errors} = Graph.validate(bad_latency)
    assert Enum.any?(latency_errors, &match?({:invalid_latency, 0}, &1))
  end

  test "incremental construction and lookup failure paths" do
    cyclic =
      Graph.new()
      |> Graph.add_node(:a)
      |> Graph.add_node(:b)
      |> Graph.connect({:a, :out}, {:b, :in})
      |> Graph.connect({:b, :out}, {:a, :in})

    assert {:error, error} = Incremental.new(cyclic, %{a: RaisePE, b: RaisePE})
    assert error.reason == :invalid_graph

    graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :in)
    assert {:error, missing} = Incremental.new(graph, %{})
    assert missing.reason == :missing_pe

    {:ok, engine} = Incremental.new(graph, %{a: {Ports1PE, seed: 1}})
    assert {:error, unknown} = Incremental.node_state(engine, :missing)
    assert unknown.reason == :unknown_node
    assert {:error, unknown_out} = Incremental.node_outputs(engine, :missing)
    assert unknown_out.reason == :unknown_node
  end

  test "invalid ports, kinds, epochs, and inputs are rejected" do
    graph =
      Graph.new()
      |> Graph.add_node(:src)
      |> Graph.add_node(:dst)
      |> Graph.add_input(:src, :in)
      |> Graph.connect({:src, :out}, {:dst, :in})

    assert {:error, mismatch} =
             Incremental.new(graph, %{src: RaisePE, dst: EventSinkPE})

    assert mismatch.reason == :port_kind_mismatch

    bad_from =
      Graph.new()
      |> Graph.add_node(:src)
      |> Graph.add_node(:dst)
      |> Graph.connect({:src, :missing}, {:dst, :in})

    assert {:error, invalid_from} = Incremental.new(bad_from, %{src: RaisePE, dst: LatestSinkPE})
    assert invalid_from.reason == :invalid_port

    {:ok, engine} = Incremental.new(graph, %{src: RaisePE, dst: LatestSinkPE})

    assert {:error, epoch} = Incremental.run_epoch(engine, %{epoch: "1", updates: []})
    assert epoch.reason == :invalid_epoch

    assert {:error, unknown} =
             Incremental.run_epoch(engine, %{
               epoch: 1,
               updates: [%{type: :latest, node: :nope, port: :in, revision: 1, value: 1}]
             })

    assert unknown.reason == :unknown_node

    assert {:error, bad_port} =
             Incremental.run_epoch(engine, %{
               epoch: 1,
               updates: [%{type: :latest, node: :src, port: :out, revision: 1, value: 1}]
             })

    assert bad_port.reason == :invalid_port

    assert {:error, bad_rev} =
             Incremental.run_epoch(engine, %{
               epoch: 1,
               updates: [%{type: :latest, node: :src, port: :in, revision: 0, value: 1}]
             })

    assert bad_rev.reason == :invalid_input

    assert {:error, bad_update} =
             Incremental.run_epoch(engine, %{epoch: 1, updates: [%{type: :other}]})

    assert bad_update.reason == :invalid_input
  end

  test "PE exceptions, invalid returns, and empty event propagation" do
    graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :in)
    {:ok, engine} = Incremental.new(graph, %{a: RaisePE})

    assert {:error, raised} =
             Incremental.run_epoch(engine, %{
               epoch: 1,
               updates: [%{type: :latest, node: :a, port: :in, revision: 1, value: :raise}]
             })

    assert raised.reason == :pe_error

    assert {:error, bad} =
             Incremental.run_epoch(engine, %{
               epoch: 1,
               updates: [%{type: :latest, node: :a, port: :in, revision: 1, value: :bad}]
             })

    assert bad.reason == :pe_error

    events =
      Graph.new()
      |> Graph.add_node(:src)
      |> Graph.add_node(:dst)
      |> Graph.add_input(:src, :in)
      |> Graph.connect({:src, :out}, {:dst, :in})

    {:ok, engine} = Incremental.new(events, %{src: EventSinkPE, dst: EventSinkPE})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{
        epoch: 1,
        updates: [%{type: :event, node: :src, port: :in, seq: 1, value: 1}]
      })

    assert :src in report.evaluated
    refute :dst in report.evaluated
    {:ok, []} = Incremental.node_state(engine, :dst)
  end
end
