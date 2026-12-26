defmodule ExSystolic.Space.GraphTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ExSystolic.{Array, Clock, Link}
  alias ExSystolic.Space.Graph

  defmodule PassPE do
    @behaviour ExSystolic.PE

    @impl true
    def init(_opts), do: nil

    @impl true
    def step(state, inputs, _tick, _context) do
      value =
        inputs
        |> Map.values()
        |> Enum.find(state, &ExSystolic.PE.present?/1)

      outputs =
        if ExSystolic.PE.present?(value) do
          %{out: value, left: value, right: value}
        else
          %{}
        end

      {value, outputs}
    end
  end

  defp diamond do
    Graph.new()
    |> Graph.add_node(:src)
    |> Graph.add_node(:left)
    |> Graph.add_node(:right)
    |> Graph.add_node(:join)
    |> Graph.add_input(:src, :in)
    |> Graph.connect({:src, :left}, {:left, :in})
    |> Graph.connect({:src, :right}, {:right, :in})
    |> Graph.connect({:left, :out}, {:join, :left})
    |> Graph.connect({:right, :out}, {:join, :right})
  end

  describe "construction" do
    test "enumerates nodes and edges in insertion order" do
      graph = diamond()
      assert Graph.coords(graph) == [:src, :left, :right, :join]

      assert Enum.map(Graph.edges(graph), & &1.from) == [
               {:src, :left},
               {:src, :right},
               {:left, :out},
               {:right, :out}
             ]
    end

    test "duplicate node raises" do
      graph = Graph.new() |> Graph.add_node(:a)

      assert_raise ArgumentError, ~r/duplicate node/, fn ->
        Graph.add_node(graph, :a)
      end
    end

    test "unknown node raises" do
      assert_raise ArgumentError, ~r/unknown node/, fn ->
        Graph.add_input(Graph.new(), :missing, :in)
      end
    end

    test "duplicate destination port raises" do
      graph =
        Graph.new()
        |> Graph.add_node(:a)
        |> Graph.add_node(:b)
        |> Graph.add_input(:b, :in)

      assert_raise ArgumentError, ~r/duplicate destination port/, fn ->
        Graph.connect(graph, {:a, :out}, {:b, :in})
      end
    end

    test "invalid latency raises" do
      graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_node(:b)

      assert_raise ArgumentError, ~r/invalid latency/, fn ->
        Graph.connect(graph, {:a, :out}, {:b, :in}, latency: 0)
      end
    end
  end

  describe "building step by step" do
    # The same operations on plain lists, which are easy to check by reading.
    defp model({:node, id}, {nodes, edges, inputs}) do
      if id in nodes, do: :error, else: {nodes ++ [id], edges, inputs}
    end

    defp model({:input, id, port}, {nodes, edges, inputs}) do
      if id in nodes and free?({id, port}, edges, inputs),
        do: {nodes, edges, inputs ++ [{id, port}]},
        else: :error
    end

    defp model({:edge, from, {id, _port} = to}, {nodes, edges, inputs}) do
      if elem(from, 0) in nodes and id in nodes and free?(to, edges, inputs),
        do: {nodes, edges ++ [%{from: from, to: to, latency: 1}], inputs},
        else: :error
    end

    defp free?(endpoint, edges, inputs) do
      endpoint not in inputs and endpoint not in Enum.map(edges, & &1.to)
    end

    defp build({:node, id}, graph), do: Graph.add_node(graph, id)
    defp build({:input, id, port}, graph), do: Graph.add_input(graph, id, port)
    defp build({:edge, from, to}, graph), do: Graph.connect(graph, from, to)

    defp operation do
      # 1 and 1.0 are different IDs.
      id = member_of([:a, :b, 1, 1.0, {:price, 1}])
      endpoint = {id, member_of([:x, :y])}

      one_of([
        {constant(:node), id},
        {constant(:input), id, member_of([:x, :y])},
        {constant(:edge), endpoint, endpoint}
      ])
    end

    property "any sequence of operations gives the same graph as plain lists" do
      check all(operations <- list_of(operation(), max_length: 40)) do
        {graph, {nodes, edges, inputs}} =
          Enum.reduce(operations, {Graph.new(), {[], [], []}}, fn operation, {graph, lists} ->
            case model(operation, lists) do
              :error ->
                assert_raise ArgumentError, fn -> build(operation, graph) end
                {graph, lists}

              lists ->
                {build(operation, graph), lists}
            end
          end)

        assert {Graph.nodes(graph), Graph.edges(graph), Graph.inputs(graph)} ==
                 {nodes, edges, inputs}

        assert graph == Graph.new(nodes: nodes, edges: edges, inputs: inputs)
      end
    end

    test "a graph made from lists can be extended" do
      graph = Graph.new(nodes: [:a, :b], inputs: [a: :x])
      graph = graph |> Graph.add_node(:c) |> Graph.connect({:a, :out}, {:c, :x})
      assert Graph.nodes(graph) == [:a, :b, :c]

      assert_raise ArgumentError, "duplicate node :b", fn -> Graph.add_node(graph, :b) end

      assert_raise ArgumentError, "duplicate destination port {:a, :x}", fn ->
        Graph.add_input(graph, :a, :x)
      end
    end

    test "inspect shows the call that builds the graph" do
      graph = diamond()
      assert "ExSystolic.Space.Graph.new([nodes: [:src, :left, " <> _ = inspect(graph)
      assert {^graph, _} = Code.eval_string(inspect(graph))
    end
  end

  describe "queries" do
    test "sources, sinks, incoming, outgoing" do
      graph = diamond()
      assert Graph.sources(graph) == [:src]
      assert Graph.sinks(graph) == [:join]
      assert length(Graph.outgoing(graph, :src)) == 2
      assert length(Graph.incoming(graph, :join)) == 2
    end

    test "unconnected nodes are valid sources and sinks" do
      graph = Graph.new() |> Graph.add_node(:lonely)
      assert {:ok, _} = Graph.validate(graph)
      assert Graph.sources(graph) == [:lonely]
      assert Graph.sinks(graph) == [:lonely]
    end

    test "topological order breaks ties by insertion order" do
      graph =
        Graph.new()
        |> Graph.add_node(:a)
        |> Graph.add_node(:b)
        |> Graph.add_node(:c)
        |> Graph.connect({:a, :out}, {:c, :left})
        |> Graph.connect({:b, :out}, {:c, :right})

      assert Graph.topological_order(graph) == [:a, :b, :c]
    end

    test "fan-out neighbors return both destinations" do
      graph = diamond()
      neighbors = Graph.neighbors(:src, graph)
      assert neighbors.left == :left
      assert neighbors.right == :right
    end

    test "one source port can fan out to several destinations" do
      graph =
        Graph.new()
        |> Graph.add_node(:src)
        |> Graph.add_node(:left)
        |> Graph.add_node(:right)
        |> Graph.connect({:src, :out}, {:left, :in})
        |> Graph.connect({:src, :out}, {:right, :in})

      assert Graph.neighbors(:src, graph).out == [:left, :right]
    end
  end

  describe "Space callbacks" do
    test "any node ID is a valid coordinate" do
      assert Graph.normalize({:price, "EQ1"}) == {:ok, {:price, "EQ1"}}
    end

    test "ports lists the connected ports of a node" do
      assert Enum.sort(Graph.ports(:src, diamond())) == [:in, :left, :right]
    end

    test "links accepts only the direction :all" do
      graph = diamond()
      assert Graph.links(graph, :all) == Graph.all_links(graph)
      assert Graph.links(graph, :west_to_east) == []
    end
  end

  describe "validation" do
    test "validate! returns a valid graph" do
      graph = diamond()
      assert Graph.validate!(graph) == graph
      assert Graph.validate_pes(graph, Map.new(Graph.nodes(graph), &{&1, PassPE})) == :ok
    end

    test "an invalid latency in a hand-built edge is reported" do
      edge = %{from: {:a, :out}, to: {:b, :in}, latency: 0}

      assert Graph.validate(Graph.new(nodes: [:a, :b], edges: [edge])) ==
               {:error, [invalid_latency: 0]}
    end

    test "detects cycles" do
      graph =
        Graph.new()
        |> Graph.add_node(:a)
        |> Graph.add_node(:b)
        |> Graph.connect({:a, :out}, {:b, :in})
        |> Graph.connect({:b, :out}, {:a, :in})

      assert Graph.validate(graph) == {:error, [cycle: [:a, :b]]}
      message = "invalid graph: [cycle: [:a, :b]]"
      assert_raise ArgumentError, message, fn -> Graph.validate!(graph) end
      assert_raise ArgumentError, ~r/cycle/, fn -> Graph.topological_order(graph) end
    end

    test "a cycle error lists only nodes on the cycle, in insertion order" do
      graph =
        [:up, :b, :a, :down]
        |> Enum.reduce(Graph.new(), &Graph.add_node(&2, &1))
        |> Graph.connect({:up, :out}, {:a, :up})
        |> Graph.connect({:a, :out}, {:b, :in})
        |> Graph.connect({:b, :out}, {:a, :in})
        |> Graph.connect({:b, :out}, {:down, :in})

      assert Graph.validate(graph) == {:error, [{:cycle, [:b, :a]}]}
    end

    test "unknown nodes at either end of an edge are reported" do
      edges = [
        %{from: {:a, :out}, to: {:missing_to, :in}, latency: 1},
        %{from: {:missing_from, :out}, to: {:a, :in}, latency: 1}
      ]

      assert Graph.validate(Graph.new(nodes: [:a], edges: edges)) ==
               {:error, [{:unknown_node, :missing_to}, {:unknown_node, :missing_from}]}
    end

    test "topological_order raises for an unknown node" do
      graph = Graph.new(nodes: [:a], edges: [%{from: {:a, :out}, to: {:b, :in}, latency: 1}])
      message = "invalid graph: [unknown_node: :b]"
      assert_raise ArgumentError, message, fn -> Graph.topological_order(graph) end
    end

    test "duplicate nodes and destinations in a hand-built graph are reported in order" do
      graph =
        Graph.new(
          nodes: [:b, :a, :b, :a],
          inputs: [{:b, :z}, {:b, :c}, {:b, :c}, {:b, :z}]
        )

      assert Graph.validate(graph) ==
               {:error,
                [
                  {:duplicate_node, :b},
                  {:duplicate_node, :a},
                  {:duplicate_destination, {:b, :z}},
                  {:duplicate_destination, {:b, :c}}
                ]}
    end

    test "validate_pes reports missing modules" do
      graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_node(:b)
      assert {:error, [{:missing_pe, :b}]} = Graph.validate_pes(graph, %{a: {PassPE, nil}})
    end
  end

  describe "clocked execution" do
    test "fan-out from one port delivers the same value to both branches" do
      graph =
        Graph.new()
        |> Graph.add_node(:src)
        |> Graph.add_node(:left)
        |> Graph.add_node(:right)
        |> Graph.add_input(:src, :in)
        |> Graph.connect({:src, :out}, {:left, :in})
        |> Graph.connect({:src, :out}, {:right, :in})
        |> Graph.validate!()

      array =
        Array.new(space: {Graph, graph})
        |> Array.fill(PassPE)
        |> Array.materialize_links()
        |> Array.input(:in, [{:src, [9]}])

      result = Clock.run(array, ticks: 2)
      assert Array.result_map(result)[:left] == 9
      assert Array.result_map(result)[:right] == 9
    end

    test "fan-out delivers the same value to both branches" do
      graph = diamond() |> Graph.validate!()

      array =
        Array.new(space: {Graph, graph})
        |> Array.fill(PassPE)
        |> Array.materialize_links()
        |> Array.input(:in, [{:src, [9]}])

      result = Clock.run(array, ticks: 3)
      assert Array.result_map(result)[:left] == 9
      assert Array.result_map(result)[:right] == 9
      assert Array.result_map(result)[:join] == 9
    end

    test "a cyclic graph is rejected when its links are created" do
      graph =
        Graph.new()
        |> Graph.add_node(:a)
        |> Graph.add_node(:b)
        |> Graph.connect({:a, :out}, {:b, :in})
        |> Graph.connect({:b, :out}, {:a, :in})

      array = Array.new(space: {Graph, graph}) |> Array.fill(PassPE)

      assert_raise ArgumentError, ~r/cycle/, fn -> Array.materialize_links(array) end
      assert_raise ArgumentError, ~r/cycle/, fn -> Array.connect(array, :all) end
    end

    test "a graph node without a PE is rejected before the first tick" do
      graph = diamond()

      array =
        Array.new(space: {Graph, graph})
        |> Array.put_pe(:src, PassPE)
        |> Array.put_pe(:left, PassPE)
        |> Array.materialize_links()

      message = ~r/no PE assigned to graph nodes \[:right, :join\]/
      assert_raise ArgumentError, message, fn -> Clock.run(array, ticks: 3) end
      assert_raise ArgumentError, message, fn -> Clock.step(array) end
    end

    test "latency above 1 delays delivery" do
      graph =
        Graph.new()
        |> Graph.add_node(:a)
        |> Graph.add_node(:b)
        |> Graph.add_input(:a, :in)
        |> Graph.connect({:a, :out}, {:b, :in}, latency: 2)
        |> Graph.validate!()

      array =
        Array.new(space: {Graph, graph})
        |> Array.fill(PassPE)
        |> Array.materialize_links()
        |> Array.input(:in, [{:a, [5]}])

      after_one = Clock.step(array)
      assert Array.result_map(after_one)[:a] == 5
      assert Array.result_map(after_one)[:b] == nil

      after_two = Clock.step(after_one)
      assert Array.result_map(after_two)[:b] == nil

      after_three = Clock.step(after_two)
      assert Array.result_map(after_three)[:b] == 5
    end

    test "all_links includes boundary and internal links" do
      graph = diamond()
      links = Graph.all_links(graph)
      assert Enum.any?(links, &(&1.to == {:src, :in}))
      assert Enum.any?(links, &match?(%Link{from: {:src, :left}, to: {:left, :in}}, &1))
    end
  end
end
