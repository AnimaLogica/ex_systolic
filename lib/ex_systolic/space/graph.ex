defmodule ExSystolic.Space.Graph do
  @moduledoc """
  A directed acyclic graph, as an `ExSystolic.Space`.

  Every edge names its source port and its destination port.  An output
  port may feed several edges.  An input port accepts one edge or one
  external input.  `nodes/1`, `edges/1` and `inputs/1` return them in
  insertion order.

  Every cycle is rejected, whatever the latency of its edges.  Nodes
  without edges are valid.

  ## Construction

      iex> alias ExSystolic.Space.Graph
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:position)
      ...>   |> Graph.add_node(:valuation)
      ...>   |> Graph.add_input(:position, :trades)
      ...>   |> Graph.add_input(:valuation, :price)
      ...>   |> Graph.connect({:position, :holding}, {:valuation, :holding})
      iex> {:ok, ^graph} = Graph.validate(graph)
      iex> Graph.topological_order(graph)
      [:position, :valuation]

  ## Execution

  A graph can run in two ways:

  - Tick by tick, with `ExSystolic.PE` modules:

        Array.new(space: {Graph, graph})
        |> Array.put_pe(:position, PositionPE)
        |> Array.put_pe(:valuation, ValuationPE)
        |> Array.materialize_links()
        |> Clock.run(ticks: 10)

  - Incrementally, with `ExSystolic.IncrementalPE` modules.  See
    `ExSystolic.Incremental`.

  Both reject an invalid graph and a node without a PE.  The clocked form
  raises `ArgumentError`; the incremental form returns an error.
  """

  @behaviour ExSystolic.Space

  alias ExSystolic.Link

  @typedoc "A node ID.  Any term, unique within the graph."
  @type node_id :: term()
  @typedoc "A port name: an atom or `{atom, term}`."
  @type port_name :: ExSystolic.Space.port_name()
  @typedoc "A port of a node, such as `{:valuation, :price}`."
  @type endpoint :: {node_id(), port_name()}

  @typedoc """
  A connection between two ports.

  - `:from` -- source node and output port
  - `:to` -- destination node and input port
  - `:latency` -- ticks before a value can be read, at least 1.
    Incremental graphs require 1.
  """
  @type edge :: %{
          from: endpoint(),
          to: endpoint(),
          latency: pos_integer()
        }

  @typedoc """
  A problem found by `validate/1` or `validate_pes/2`.

  - `{:duplicate_node, node}` -- the ID appears more than once
  - `{:unknown_node, node}` -- an edge or input uses a node that is not in
    the graph
  - `{:duplicate_destination, endpoint}` -- an input port has more than one
    source
  - `{:invalid_latency, value}` -- not an integer of at least 1
  - `{:cycle, nodes}` -- nodes on a cycle, or on a path between two
    cycles, in insertion order
  - `{:missing_pe, node}` -- no PE was given for the node
  """
  @type error ::
          {:duplicate_node, node_id()}
          | {:unknown_node, node_id()}
          | {:duplicate_destination, endpoint()}
          | {:invalid_latency, term()}
          | {:cycle, [node_id()]}
          | {:missing_pe, node_id()}

  @typedoc """
  A graph.  The fields are internal.  Read a graph with `nodes/1`, `edges/1`
  and `inputs/1`.
  """
  # Lists are newest first, so that adding an item does not copy them.  `known`
  # holds every node ID and `taken` every connected input port, for lookups.
  # They are plain maps because the opaque type of MapSet causes false Dialyzer
  # warnings on Elixir 1.20 release candidates.
  @type t :: %__MODULE__{
          reversed_nodes: [node_id()],
          reversed_edges: [edge()],
          reversed_inputs: [endpoint()],
          known: %{node_id() => true},
          taken: %{endpoint() => true}
        }

  defstruct reversed_nodes: [], reversed_edges: [], reversed_inputs: [], known: %{}, taken: %{}

  @doc """
  Creates a graph, empty by default.

  ## Options

  - `:nodes` -- list of node IDs
  - `:edges` -- list of `t:edge/0` maps
  - `:inputs` -- list of `{node, port}` that receive external data

  Unlike `add_node/2`, `add_input/3` and `connect/4`, this function does not
  check the lists.  `validate/1` reports every problem in them at once.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> Graph.new() |> Graph.nodes()
      []
      iex> edge = %{from: {:a, :out}, to: {:b, :in}, latency: 1}
      iex> graph = Graph.new(nodes: [:a, :b], edges: [edge], inputs: [a: :price])
      iex> graph == Graph.new()
      ...> |> Graph.add_node(:a)
      ...> |> Graph.add_node(:b)
      ...> |> Graph.add_input(:a, :price)
      ...> |> Graph.connect({:a, :out}, {:b, :in})
      true
      iex> Graph.new(nodes: [:a, :a]) |> Graph.validate()
      {:error, [duplicate_node: :a]}

  """
  @spec new(nodes: [node_id()], edges: [edge()], inputs: [endpoint()]) :: t()
  def new(opts \\ []) do
    opts = Keyword.validate!(opts, nodes: [], edges: [], inputs: [])
    destinations = opts[:inputs] ++ Enum.map(opts[:edges], & &1.to)

    %__MODULE__{
      reversed_nodes: Enum.reverse(opts[:nodes]),
      reversed_edges: Enum.reverse(opts[:edges]),
      reversed_inputs: Enum.reverse(opts[:inputs]),
      known: Map.new(opts[:nodes], &{&1, true}),
      taken: Map.new(destinations, &{&1, true})
    }
  end

  @doc """
  Returns the node IDs, in insertion order.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> Graph.new() |> Graph.add_node(:b) |> Graph.add_node(:a) |> Graph.nodes()
      [:b, :a]

  """
  @spec nodes(t()) :: [node_id()]
  def nodes(%__MODULE__{} = graph), do: Enum.reverse(graph.reversed_nodes)

  @doc """
  Returns the connections between nodes, in insertion order.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_node(:b)
      iex> graph |> Graph.connect({:a, :out}, {:b, :in}) |> Graph.edges()
      [%{from: {:a, :out}, to: {:b, :in}, latency: 1}]

  """
  @spec edges(t()) :: [edge()]
  def edges(%__MODULE__{} = graph), do: Enum.reverse(graph.reversed_edges)

  @doc """
  Returns the ports that receive external data, in insertion order.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :price) |> Graph.inputs()
      [a: :price]

  """
  @spec inputs(t()) :: [endpoint()]
  def inputs(%__MODULE__{} = graph), do: Enum.reverse(graph.reversed_inputs)

  @doc """
  Adds a node.

  Raises `ArgumentError` if the ID is already in the graph.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_node({:price, "EQ1"})
      iex> Graph.nodes(graph)
      [:a, {:price, "EQ1"}]
      iex> Graph.add_node(graph, :a)
      ** (ArgumentError) duplicate node :a

  """
  @spec add_node(t(), node_id()) :: t()
  def add_node(%__MODULE__{} = graph, id) do
    if is_map_key(graph.known, id) do
      raise ArgumentError, "duplicate node #{inspect(id)}"
    end

    %{
      graph
      | reversed_nodes: [id | graph.reversed_nodes],
        known: Map.put(graph.known, id, true)
    }
  end

  @doc """
  Declares that `port` of `node` receives external data.

  Raises `ArgumentError` if the node is unknown, or if the port already
  has an edge or an external input.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_input(:a, :price)
      iex> Graph.inputs(graph)
      [a: :price]
      iex> Graph.add_input(graph, :a, :price)
      ** (ArgumentError) duplicate destination port {:a, :price}

  """
  @spec add_input(t(), node_id(), port_name()) :: t()
  def add_input(%__MODULE__{} = graph, node, port) do
    ensure_node!(graph, node)
    endpoint = {node, port}
    graph = take_destination!(graph, endpoint)
    %{graph | reversed_inputs: [endpoint | graph.reversed_inputs]}
  end

  @doc """
  Connects an output port to an input port.

  Connect the same output port several times to send its value to several
  nodes.  This function does not check for cycles; `validate/1` does.

  Raises `ArgumentError` if a node is unknown, the latency is invalid, or
  the input port already has an edge or an external input.

  ## Options

  - `:latency` -- ticks before a value can be read.  Integer of at least 1,
    default 1.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_node(:b)
      iex> graph = Graph.connect(graph, {:a, :out}, {:b, :in}, latency: 2)
      iex> Graph.edges(graph)
      [%{from: {:a, :out}, to: {:b, :in}, latency: 2}]
      iex> Graph.connect(graph, {:a, :out}, {:missing, :in})
      ** (ArgumentError) unknown node :missing

  """
  @spec connect(t(), endpoint(), endpoint(), keyword()) :: t()
  def connect(%__MODULE__{} = graph, {from_node, from_port}, {to_node, to_port}, opts \\ []) do
    ensure_node!(graph, from_node)
    ensure_node!(graph, to_node)
    latency = Keyword.get(opts, :latency, 1)

    unless is_integer(latency) and latency >= 1 do
      raise ArgumentError, "invalid latency #{inspect(latency)}"
    end

    dest = {to_node, to_port}
    graph = take_destination!(graph, dest)
    edge = %{from: {from_node, from_port}, to: dest, latency: latency}
    %{graph | reversed_edges: [edge | graph.reversed_edges]}
  end

  @doc """
  Validates the graph.

  Returns `{:ok, graph}`, or `{:error, errors}` with every problem found.
  See `t:error/0`.  Cycles are checked only when every node is known.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:a)
      ...>   |> Graph.add_node(:b)
      ...>   |> Graph.connect({:a, :out}, {:b, :in})
      iex> {:ok, ^graph} = Graph.validate(graph)
      iex> graph |> Graph.connect({:b, :out}, {:a, :in}) |> Graph.validate()
      {:error, [cycle: [:a, :b]]}

  """
  @spec validate(t()) :: {:ok, t()} | {:error, [error()]}
  def validate(%__MODULE__{} = graph) do
    unknown = unknown_node_errors(graph)

    # Cycles can only be found when every edge leads to a known node.
    cycles = if unknown == [], do: cycle_errors(graph), else: []

    errors =
      duplicate_node_errors(graph) ++
        unknown ++ duplicate_destination_errors(graph) ++ latency_errors(graph) ++ cycles

    if errors == [], do: {:ok, graph}, else: {:error, errors}
  end

  @doc """
  Returns the graph, or raises `ArgumentError` if it is invalid.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph = Graph.new(nodes: [:a, :b])
      iex> Graph.validate!(graph) == graph
      true
      iex> Graph.validate!(Graph.new(nodes: [:a, :a]))
      ** (ArgumentError) invalid graph: [duplicate_node: :a]

  """
  @spec validate!(t()) :: t()
  def validate!(%__MODULE__{} = graph) do
    case validate(graph) do
      {:ok, graph} ->
        graph

      {:error, errors} ->
        raise ArgumentError, "invalid graph: #{inspect(errors)}"
    end
  end

  @doc """
  Returns nodes with no incoming edges, in insertion order.

  External inputs are not edges.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:a)
      ...>   |> Graph.add_node(:b)
      ...>   |> Graph.connect({:a, :out}, {:b, :in})
      iex> Graph.sources(graph)
      [:a]

  """
  @spec sources(t()) :: [node_id()]
  def sources(%__MODULE__{} = graph) do
    incoming = MapSet.new(edges(graph), fn edge -> elem(edge.to, 0) end)
    Enum.reject(nodes(graph), &MapSet.member?(incoming, &1))
  end

  @doc """
  Returns nodes with no outgoing edges, in insertion order.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:a)
      ...>   |> Graph.add_node(:b)
      ...>   |> Graph.connect({:a, :out}, {:b, :in})
      iex> Graph.sinks(graph)
      [:b]

  """
  @spec sinks(t()) :: [node_id()]
  def sinks(%__MODULE__{} = graph) do
    outgoing = MapSet.new(edges(graph), fn edge -> elem(edge.from, 0) end)
    Enum.reject(nodes(graph), &MapSet.member?(outgoing, &1))
  end

  @doc """
  Returns the incoming edges of a node, in insertion order.

  Returns `[]` for an unknown node.  Scans every edge.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:a)
      ...>   |> Graph.add_node(:b)
      ...>   |> Graph.connect({:a, :out}, {:b, :in})
      iex> Graph.incoming(graph, :b)
      [%{from: {:a, :out}, to: {:b, :in}, latency: 1}]
      iex> Graph.incoming(graph, :a)
      []

  """
  @spec incoming(t(), node_id()) :: [edge()]
  def incoming(%__MODULE__{} = graph, node) do
    Enum.filter(edges(graph), fn edge -> elem(edge.to, 0) == node end)
  end

  @doc """
  Returns the outgoing edges of a node, in insertion order.

  Returns `[]` for an unknown node.  Scans every edge.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:a)
      ...>   |> Graph.add_node(:b)
      ...>   |> Graph.connect({:a, :out}, {:b, :in})
      iex> Graph.outgoing(graph, :a)
      [%{from: {:a, :out}, to: {:b, :in}, latency: 1}]
      iex> Graph.outgoing(graph, :b)
      []

  """
  @spec outgoing(t(), node_id()) :: [edge()]
  def outgoing(%__MODULE__{} = graph, node) do
    Enum.filter(edges(graph), fn edge -> elem(edge.from, 0) == node end)
  end

  @doc """
  Returns the nodes so that every edge leads to a later node.

  Nodes that could come in any order keep their insertion order.  Raises
  `ArgumentError` if the graph has a cycle or an unknown node.

  ## Examples

      iex> alias ExSystolic.Space.Graph
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:last)
      ...>   |> Graph.add_node(:first)
      ...>   |> Graph.connect({:first, :out}, {:last, :in})
      iex> Graph.topological_order(graph)
      [:first, :last]
      iex> graph |> Graph.connect({:last, :out}, {:first, :in}) |> Graph.topological_order()
      ** (ArgumentError) graph contains a cycle: [:last, :first]

  """
  @spec topological_order(t()) :: [node_id()]
  def topological_order(%__MODULE__{} = graph) do
    case unknown_node_errors(graph) do
      [] -> :ok
      errors -> raise ArgumentError, "invalid graph: #{inspect(errors)}"
    end

    case kahn(graph) do
      {:ok, order} -> order
      {:error, cycle} -> raise ArgumentError, "graph contains a cycle: #{inspect(cycle)}"
    end
  end

  @doc """
  Checks that `pes`, a map keyed by node ID, has an entry for every node.

  ## Examples

      iex> alias ExSystolic.{PE.MAC, Space.Graph}
      iex> graph = Graph.new() |> Graph.add_node(:a) |> Graph.add_node(:b)
      iex> Graph.validate_pes(graph, %{a: MAC, b: MAC})
      :ok
      iex> Graph.validate_pes(graph, %{a: MAC})
      {:error, [missing_pe: :b]}

  """
  @spec validate_pes(t(), map()) :: :ok | {:error, [error()]}
  def validate_pes(%__MODULE__{} = graph, pes) when is_map(pes) do
    missing =
      nodes(graph)
      |> Enum.reject(&Map.has_key?(pes, &1))
      |> Enum.map(&{:missing_pe, &1})

    if missing == [], do: :ok, else: {:error, missing}
  end

  @impl true
  def normalize(coord) do
    {:ok, coord}
  end

  @impl true
  def neighbors(coord, %__MODULE__{} = graph) do
    graph
    |> outgoing(coord)
    |> Enum.group_by(fn edge -> elem(edge.from, 1) end, fn edge -> elem(edge.to, 0) end)
    |> Map.new(fn
      {port, [dest]} -> {port, dest}
      {port, dests} -> {port, dests}
    end)
  end

  @impl true
  def ports(coord, %__MODULE__{} = graph) do
    input_ports = for {node, port} <- inputs(graph), node == coord, do: port

    edge_ports =
      edges(graph)
      |> Enum.flat_map(fn edge ->
        ports = []
        ports = if elem(edge.from, 0) == coord, do: [elem(edge.from, 1) | ports], else: ports
        ports = if elem(edge.to, 0) == coord, do: [elem(edge.to, 1) | ports], else: ports
        ports
      end)

    (input_ports ++ edge_ports) |> Enum.uniq()
  end

  @impl true
  def coords(%__MODULE__{} = graph), do: nodes(graph)

  @impl true
  def links(%__MODULE__{} = graph, :all), do: all_links(graph)
  def links(%__MODULE__{}, _direction), do: []

  @impl true
  def all_links(%__MODULE__{} = graph) do
    validate!(graph)

    boundary =
      Enum.map(inputs(graph), fn {node, port} ->
        Link.new({{:input, node}, port}, {node, port})
      end)

    internal =
      Enum.map(edges(graph), fn edge ->
        Link.new(edge.from, edge.to, latency: edge.latency)
      end)

    boundary ++ internal
  end

  defp ensure_node!(graph, node) do
    unless is_map_key(graph.known, node) do
      raise ArgumentError, "unknown node #{inspect(node)}"
    end
  end

  defp take_destination!(graph, endpoint) do
    if is_map_key(graph.taken, endpoint) do
      raise ArgumentError, "duplicate destination port #{inspect(endpoint)}"
    end

    %{graph | taken: Map.put(graph.taken, endpoint, true)}
  end

  defp duplicate_node_errors(graph) do
    nodes(graph) |> duplicates() |> Enum.map(&{:duplicate_node, &1})
  end

  defp unknown_node_errors(graph) do
    from_edges = Enum.flat_map(edges(graph), &[elem(&1.from, 0), elem(&1.to, 0)])
    from_inputs = Enum.map(inputs(graph), &elem(&1, 0))

    (from_edges ++ from_inputs)
    |> Enum.reject(&is_map_key(graph.known, &1))
    |> Enum.uniq()
    |> Enum.map(&{:unknown_node, &1})
  end

  defp duplicate_destination_errors(graph) do
    (inputs(graph) ++ Enum.map(edges(graph), & &1.to))
    |> duplicates()
    |> Enum.map(&{:duplicate_destination, &1})
  end

  # Returns repeated items once each, in order of first appearance.
  defp duplicates(items) do
    counts = Enum.frequencies(items)
    items |> Enum.uniq() |> Enum.filter(&(Map.fetch!(counts, &1) > 1))
  end

  defp latency_errors(graph) do
    edges(graph)
    |> Enum.filter(fn edge -> not (is_integer(edge.latency) and edge.latency >= 1) end)
    |> Enum.map(fn edge -> {:invalid_latency, edge.latency} end)
  end

  defp cycle_errors(graph) do
    case kahn(graph) do
      {:ok, _} -> []
      {:error, cycle} -> [{:cycle, cycle}]
    end
  end

  # Kahn's algorithm.  Nodes left after a forward pass are on a cycle or
  # downstream of one.  A second pass against the edges removes those that
  # are only downstream.
  defp kahn(graph) do
    nodes = Enum.uniq(nodes(graph))
    pairs = Enum.map(edges(graph), &{elem(&1.from, 0), elem(&1.to, 0)})

    case peel(nodes, pairs) do
      {order, []} ->
        {:ok, order}

      {_order, left} ->
        kept = Map.new(left, &{&1, true})

        reversed =
          for {from, to} <- pairs, is_map_key(kept, from), is_map_key(kept, to), do: {to, from}

        {_downstream, cycle} = peel(left, reversed)
        {:error, cycle}
    end
  end

  # Repeatedly removes the first node with no incoming pair.  Returns the
  # removed nodes in removal order and the others in their original order.
  defp peel(nodes, pairs) do
    index = nodes |> Enum.with_index() |> Map.new()
    targets = Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))
    indegree = Enum.frequencies_by(pairs, &elem(&1, 1))

    ready =
      for {node, position} <- Enum.with_index(nodes), not is_map_key(indegree, node) do
        {position, node}
      end

    removed = peel_ready(:gb_sets.from_list(ready), index, targets, indegree, [])
    removed_set = Map.new(removed, &{&1, true})
    {Enum.reverse(removed), Enum.reject(nodes, &is_map_key(removed_set, &1))}
  end

  defp peel_ready(ready, index, targets, indegree, removed) do
    if :gb_sets.is_empty(ready) do
      removed
    else
      {{_position, node}, ready} = :gb_sets.take_smallest(ready)

      {ready, indegree} =
        targets
        |> Map.get(node, [])
        |> Enum.reduce({ready, indegree}, &release(&1, &2, index))

      peel_ready(ready, index, targets, indegree, [node | removed])
    end
  end

  defp release(node, {ready, indegree}, index) do
    case Map.fetch!(indegree, node) do
      1 -> {:gb_sets.add_element({Map.fetch!(index, node), node}, ready), indegree}
      count -> {ready, Map.put(indegree, node, count - 1)}
    end
  end
end

defimpl Inspect, for: ExSystolic.Space.Graph do
  import Inspect.Algebra

  alias ExSystolic.Space.Graph

  # Shown as the call that builds the same graph, in insertion order.
  def inspect(graph, opts) do
    lists = [nodes: Graph.nodes(graph), edges: Graph.edges(graph), inputs: Graph.inputs(graph)]
    concat(["ExSystolic.Space.Graph.new(", to_doc(lists, opts), ")"])
  end
end
