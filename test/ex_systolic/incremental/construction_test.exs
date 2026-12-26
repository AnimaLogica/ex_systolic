defmodule ExSystolic.Incremental.ConstructionTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Incremental
  alias ExSystolic.Incremental.Error
  alias ExSystolic.Space.Graph

  defmodule PortsPE do
    @moduledoc false
    @behaviour ExSystolic.IncrementalPE
    @impl true
    def init(_opts), do: nil
    @impl true
    def ports(opts), do: opts[:ports]
    @impl true
    def update(state, _inputs, _ctx), do: {:ok, state, %{}}
  end

  defp graph, do: Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :in)
  defp new(graph, ports), do: Incremental.new(graph, %{a: {PortsPE, ports: ports}})
  defp input(name, extra \\ %{}), do: Map.merge(%{name: name, dir: :in, kind: :latest}, extra)

  test "an external input on an undeclared port is rejected" do
    graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :typo)

    assert {:error, %Error{reason: :invalid_port, node: :a, details: :typo}} =
             new(graph, [input(:in, %{required: false})])
  end

  test "an external input on an output port is rejected" do
    assert {:error, %Error{reason: :invalid_port, node: :a, details: :in}} =
             new(graph(), [%{name: :in, dir: :out, kind: :latest}])
  end

  test "every unconnected required input is reported in declaration order" do
    assert {:error, %Error{reason: :unconnected_port, details: details}} =
             new(graph(), [input(:in), input(:z), input(:b), input(:c, %{required: false})])

    assert details == [{:a, :z}, {:a, :b}]
  end

  test "a node without a PE is rejected" do
    assert {:error, %Error{reason: :missing_pe, details: [missing_pe: :a]}} =
             Incremental.new(graph(), %{})
  end

  test "a cyclic graph is rejected" do
    graph =
      Graph.new()
      |> Graph.add_node(:a)
      |> Graph.add_node(:b)
      |> Graph.connect({:a, :out}, {:b, :in})
      |> Graph.connect({:b, :out}, {:a, :in})

    assert {:error, %Error{reason: :invalid_graph, details: [cycle: [:a, :b]]}} =
             Incremental.new(graph, %{a: PortsPE, b: PortsPE})
  end

  describe "edges" do
    defp connected(from_port, source_kind) do
      graph = graph() |> Graph.add_node(:b) |> Graph.connect({:a, from_port}, {:b, :in})

      Incremental.new(graph, %{
        a: {PortsPE, ports: [input(:in), %{name: :out, dir: :out, kind: source_kind}]},
        b: {PortsPE, ports: [input(:in)]}
      })
    end

    test "an undeclared source port is rejected" do
      assert {:error, %Error{reason: :invalid_port, node: :a, details: :missing}} =
               connected(:missing, :latest)
    end

    test "both ports must be of the same kind" do
      assert {:error, %Error{reason: :port_kind_mismatch, details: details}} =
               connected(:out, :events)

      assert details == {{:a, :out}, {:b, :in}, :events, :latest}
    end
  end

  test "a PE for a node outside the graph is rejected" do
    pes = %{a: {PortsPE, ports: [input(:in)]}, ghost: PortsPE}

    assert {:error, %Error{reason: :unknown_node, details: [:ghost]}} =
             Incremental.new(graph(), pes)
  end

  for {name, ports} <- [
        {"duplicate names",
         quote(do: [%{name: :in, dir: :in, kind: :latest}, %{name: :in, dir: :in, kind: :events}])},
        {"an unknown kind", quote(do: [%{name: :in, dir: :in, kind: :lates}])},
        {"an unknown direction", quote(do: [%{name: :in, dir: :input, kind: :latest}])},
        {"a non-boolean :required",
         quote(do: [%{name: :in, dir: :in, kind: :latest, required: :yes}])},
        {"an invalid name", quote(do: [%{name: "in", dir: :in, kind: :latest}])},
        {"a missing key", quote(do: [%{name: :in, dir: :in}])},
        {"a declaration that is not a list", quote(do: %{})}
      ] do
    test "#{name} in port declarations is rejected" do
      assert {:error, %Error{reason: :invalid_port_spec, node: :a}} = new(graph(), unquote(ports))
    end
  end
end
