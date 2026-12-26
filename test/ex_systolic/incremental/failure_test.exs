defmodule ExSystolic.Incremental.FailureTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Incremental
  alias ExSystolic.Incremental.Error
  alias ExSystolic.Space.Graph

  defmodule FunPE do
    @moduledoc false
    @behaviour ExSystolic.IncrementalPE

    @default_ports [
      %{name: :in, dir: :in, kind: :latest},
      %{name: :out, dir: :out, kind: :latest},
      %{name: :events, dir: :out, kind: :events}
    ]

    @impl true
    def init(opts), do: Keyword.get(opts, :init, fn -> 0 end).()

    @impl true
    def ports(opts), do: Keyword.get(opts, :ports, fn -> @default_ports end).()

    @impl true
    def update(state, %{in: fun}, _ctx) when is_function(fun, 1), do: fun.(state)
    def update(state, %{in: value}, _ctx), do: {:ok, state + 1, %{out: value}}

    @impl true
    def compare(_port, _old, :raise_in_compare), do: raise("compare failed")
    def compare(_port, _old, :throw_in_compare), do: throw(:compare_failed)
    def compare(_port, _old, :bad_compare), do: :maybe
    def compare(_port, old, new), do: old === new
  end

  defp graph, do: Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :in)

  defp engine do
    {:ok, engine} = Incremental.new(graph(), %{a: FunPE})
    run!(engine, 1, :first)
  end

  defp run(engine, epoch, value) do
    Incremental.run_epoch(engine, %{
      epoch: epoch,
      updates: [%{type: :latest, node: :a, port: :in, revision: epoch, value: value}]
    })
  end

  defp run!(engine, epoch, value) do
    {:ok, next, _report} = run(engine, epoch, value)
    next
  end

  defp assert_still_usable(engine) do
    assert Incremental.node_state(engine, :a) == {:ok, 1}
    next = run!(engine, 2, :recovered)
    assert Incremental.node_state(next, :a) == {:ok, 2}
    assert {:ok, %{out: :recovered}} = Incremental.node_outputs(next, :a)
  end

  describe "callback failures while running an epoch" do
    for {name, kind, fun} <- [
          {"raise", :error, quote(do: fn _ -> raise "boom" end)},
          {"throw", :throw, quote(do: fn _ -> throw(:boom) end)},
          {"exit", :exit, quote(do: fn _ -> exit(:boom) end)}
        ] do
      test "#{name} in update/3 names the node and keeps the engine usable" do
        engine = engine()

        assert {:error, %Error{reason: :pe_error, node: :a, details: details}} =
                 run(engine, 2, unquote(fun))

        assert {:callback_failed, :update, unquote(kind), _value, stacktrace} = details
        assert is_list(stacktrace)
        assert_still_usable(engine)
      end
    end

    for {value, kind} <- [raise_in_compare: :error, throw_in_compare: :throw] do
      test "#{value} is reported as a compare/3 failure" do
        engine = engine()

        assert {:error, %Error{reason: :pe_error, node: :a, details: details}} =
                 run(engine, 2, unquote(value))

        assert {:callback_failed, :compare, unquote(kind), _value, _stacktrace} = details
        assert_still_usable(engine)
      end
    end

    test "compare/3 must return a boolean" do
      engine = engine()

      assert {:error, %Error{reason: :pe_error, node: :a, details: details}} =
               run(engine, 2, :bad_compare)

      assert details == {:invalid_return, :compare, :maybe}
      assert_still_usable(engine)
    end

    test "an unexpected update/3 return is an error" do
      engine = engine()

      assert {:error, %Error{reason: :pe_error, node: :a, details: details}} =
               run(engine, 2, fn _ -> :nope end)

      assert details == {:invalid_return, :update, :nope}
      assert_still_usable(engine)
    end

    test "a returned error keeps its reason" do
      assert {:error, %Error{reason: :pe_error, node: :a, details: :oversell}} =
               run(engine(), 2, fn _ -> {:error, :oversell} end)
    end
  end

  describe "callback failures while building an engine" do
    test "init/1 failures name the node" do
      pes = %{a: {FunPE, init: fn -> throw(:no_state) end}}

      assert {:error, %Error{reason: :pe_error, node: :a, details: details}} =
               Incremental.new(graph(), pes)

      assert {:callback_failed, :init, :throw, :no_state, _} = details
    end

    test "ports/1 failures name the node" do
      pes = %{a: {FunPE, ports: fn -> raise "no ports" end}}

      assert {:error, %Error{reason: :pe_error, node: :a, details: details}} =
               Incremental.new(graph(), pes)

      assert {:callback_failed, :ports, :error, %RuntimeError{message: "no ports"}, _} = details
    end

    test "a malformed PE entry is an error" do
      assert {:error, %Error{reason: :invalid_pe, node: :a, details: {FunPE, :not_a_list}}} =
               Incremental.new(graph(), %{a: {FunPE, :not_a_list}})
    end
  end

  describe "invalid outputs" do
    test "an undeclared output port is rejected" do
      engine = engine()

      assert {:error, %Error{reason: :invalid_output, node: :a, details: details}} =
               run(engine, 2, fn state -> {:ok, state, %{typo: 1, out: 2}} end)

      assert details == {:undeclared_ports, [:typo]}
      assert_still_usable(engine)
    end

    test "writing to an input port is rejected" do
      assert {:error, %Error{reason: :invalid_output, details: {:undeclared_ports, [:in]}}} =
               run(engine(), 2, fn state -> {:ok, state, %{in: 1}} end)
    end

    for value <- [nil, :single, quote(do: %{id: 1})] do
      test "an events output of #{Macro.to_string(value)} is rejected" do
        value = unquote(value)

        assert {:error, %Error{reason: :invalid_output, node: :a, details: details}} =
                 run(engine(), 2, fn state -> {:ok, state, %{events: value}} end)

        assert details == {:not_a_list, :events, value}
      end
    end

    test "an event whose payload is a list is delivered as one event" do
      sink_ports = [%{name: :in, dir: :in, kind: :events}]

      defmodule ListSink do
        @behaviour ExSystolic.IncrementalPE
        def init(_), do: []
        def ports(opts), do: opts[:ports]
        def update(state, %{in: events}, _), do: {:ok, state ++ events, %{}}
      end

      graph = graph() |> Graph.add_node(:b) |> Graph.connect({:a, :events}, {:b, :in})
      {:ok, engine} = Incremental.new(graph, %{a: FunPE, b: {ListSink, ports: sink_ports}})
      engine = run!(engine, 1, fn state -> {:ok, state, %{events: [[1, 2], nil]}} end)
      assert Incremental.node_state(engine, :b) == {:ok, [[1, 2], nil]}
    end
  end

  test "reading a node that does not exist is an error" do
    engine = engine()

    assert {:error, %Error{reason: :unknown_node, details: :missing}} =
             Incremental.node_state(engine, :missing)

    assert {:error, %Error{reason: :unknown_node, details: :missing}} =
             Incremental.node_outputs(engine, :missing)
  end

  describe "invalid batches" do
    test "a missing :updates key is rejected" do
      assert {:error, %Error{reason: :invalid_batch, details: :missing_updates}} =
               Incremental.run_epoch(engine(), %{epoch: 2})
    end

    test "unknown keys are rejected" do
      assert {:error, %Error{reason: :invalid_batch, details: {:unknown_keys, [:update]}}} =
               Incremental.run_epoch(engine(), %{epoch: 2, updates: [], update: []})
    end

    test "updates must be a list" do
      assert {:error, %Error{reason: :invalid_batch, details: {:updates_not_a_list, %{}}}} =
               Incremental.run_epoch(engine(), %{epoch: 2, updates: %{}})
    end

    for type <- [:latest, :event] do
      test "a #{type} update without :value is rejected" do
        update = %{type: unquote(type), node: :a, port: :in, revision: 2, seq: 1}

        assert {:error, %Error{reason: :invalid_input, node: :a, details: {:missing, :value}}} =
                 Incremental.run_epoch(engine(), %{epoch: 2, updates: [update]})
      end
    end

    test "the epoch must be an integer" do
      assert {:error, %Error{reason: :invalid_epoch, details: "2"}} =
               Incremental.run_epoch(engine(), %{epoch: "2", updates: []})
    end

    for {name, change, expected} <- [
          {"an unknown node", %{node: :nope}, {:unknown_node, nil, :nope}},
          {"an output port", %{port: :out}, {:invalid_port, :a, :out}},
          {"revision 0", %{revision: 0}, {:invalid_input, :a, {:revision, 0}}}
        ] do
      test "an update with #{name} is rejected" do
        update = %{type: :latest, node: :a, port: :in, revision: 2, value: 1}
        update = Map.merge(update, unquote(Macro.escape(change)))

        assert {:error, %Error{} = error} =
                 Incremental.run_epoch(engine(), %{epoch: 2, updates: [update]})

        assert {error.reason, error.node, error.details} == unquote(Macro.escape(expected))
      end
    end

    test "an update of an unknown type is rejected" do
      assert {:error, %Error{reason: :invalid_input, details: %{type: :other}}} =
               Incremental.run_epoch(engine(), %{epoch: 2, updates: [%{type: :other}]})
    end

    test "nil is a valid value" do
      engine = run!(engine(), 2, nil)
      assert {:ok, %{out: nil}} = Incremental.node_outputs(engine, :a)
    end

    test "an explicitly empty batch commits" do
      assert {:ok, _engine, report} =
               Incremental.run_epoch(engine(), %{epoch: 2, updates: []})

      assert report.evaluated == []
    end
  end
end
