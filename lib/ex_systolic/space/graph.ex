defmodule ExSystolic.Space.Graph do
  @moduledoc """
  A directed graph implementation of the Space behaviour.

  Nodes and edges are enumerated in insertion order.  Every edge names
  its source port and destination port.  Each destination port accepts
  one edge.  External inputs are declared explicitly and become
  boundary links.

  Cycles are rejected.  Unconnected nodes are valid.

  ## Construction

      graph =
        Graph.new()
        |> Graph.add_node(:position)
        |> Graph.add_node(:valuation)
        |> Graph.add_input(:position, :trades)
        |> Graph.add_input(:valuation, :price)
        |> Graph.connect({:position, :holding}, {:valuation, :holding})

      {:ok, graph} = Graph.validate(graph)

  Use the validated graph as a space:

      Array.new(space: {Graph, graph})
      |> Array.put_pe(:position, PositionPE)
      |> Array.materialize_links()

  ## Explicit-delay feedback

  v0.3.0 rejects every cycle.  A later release could allow a cycle when
  every feedback edge has latency of at least 1.
  """

  @behaviour ExSystolic.Space

  alias ExSystolic.Link

  @type node_id :: term()
  @type port_name :: ExSystolic.Space.port_name()
  @type endpoint :: {node_id(), port_name()}

  @type edge :: %{
          from: endpoint(),
          to: endpoint(),
          latency: pos_integer()
        }

  @type error ::
          {:duplicate_node, node_id()}
          | {:unknown_node, node_id()}
          | {:duplicate_destination, endpoint()}
          | {:invalid_latency, term()}
          | {:cycle, [node_id()]}
          | {:missing_pe, node_id()}

  @type t :: %__MODULE__{
          nodes: [node_id()],
          edges: [edge()],
          inputs: [endpoint()]
        }

  defstruct nodes: [], edges: [], inputs: []

  @doc """
  Creates an empty graph.
  """
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc """
  Adds a node.  Duplicate IDs raise `ArgumentError`.
  """
  @spec add_node(t(), node_id()) :: t()
  def add_node(%__MODULE__{nodes: nodes} = graph, id) do
    if id in nodes do
      raise ArgumentError, "duplicate node #{inspect(id)}"
    end

    %{graph | nodes: nodes ++ [id]}
  end

  @doc """
  Declares an external input on `node` and `port`.

  The destination port must be free.  Unknown nodes raise.
  """
  @spec add_input(t(), node_id(), port_name()) :: t()
  def add_input(%__MODULE__{} = graph, node, port) do
    ensure_node!(graph, node)
    endpoint = {node, port}
    ensure_destination_free!(graph, endpoint)
    %{graph | inputs: graph.inputs ++ [endpoint]}
  end

  @doc """
  Connects `{from_node, from_port}` to `{to_node, to_port}`.

  Options:
  - `:latency` -- positive integer, default 1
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
    ensure_destination_free!(graph, dest)

    edge = %{from: {from_node, from_port}, to: dest, latency: latency}
    %{graph | edges: graph.edges ++ [edge]}
  end

  @doc """
  Validates the graph.

  Returns `{:ok, graph}` or `{:error, errors}` with structured errors
  for unknown nodes, duplicate destinations, invalid latency, and
  cycles.  Duplicate nodes are rejected at `add_node/2`.
  """
  @spec validate(t()) :: {:ok, t()} | {:error, [error()]}
  def validate(%__MODULE__{} = graph) do
    errors =
      unknown_node_errors(graph) ++
        duplicate_destination_errors(graph) ++
        latency_errors(graph) ++
        cycle_errors(graph)

    if errors == [], do: {:ok, graph}, else: {:error, errors}
  end

  @doc """
  Validates the graph or raises `ArgumentError`.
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
  Returns nodes with no incoming internal edges, in insertion order.
  """
  @spec sources(t()) :: [node_id()]
  def sources(%__MODULE__{} = graph) do
    incoming = MapSet.new(graph.edges, fn edge -> elem(edge.to, 0) end)
    Enum.reject(graph.nodes, &MapSet.member?(incoming, &1))
  end

  @doc """
  Returns nodes with no outgoing internal edges, in insertion order.
  """
  @spec sinks(t()) :: [node_id()]
  def sinks(%__MODULE__{} = graph) do
    outgoing = MapSet.new(graph.edges, fn edge -> elem(edge.from, 0) end)
    Enum.reject(graph.nodes, &MapSet.member?(outgoing, &1))
  end

  @doc """
  Returns incoming edges of a node, in insertion order.
  """
  @spec incoming(t(), node_id()) :: [edge()]
  def incoming(%__MODULE__{} = graph, node) do
    Enum.filter(graph.edges, fn edge -> elem(edge.to, 0) == node end)
  end

  @doc """
  Returns outgoing edges of a node, in insertion order.
  """
  @spec outgoing(t(), node_id()) :: [edge()]
  def outgoing(%__MODULE__{} = graph, node) do
    Enum.filter(graph.edges, fn edge -> elem(edge.from, 0) == node end)
  end

  @doc """
  Returns a deterministic topological order.

  Ties break by insertion order.  Raises if the graph contains a cycle.
  """
  @spec topological_order(t()) :: [node_id()]
  def topological_order(%__MODULE__{} = graph) do
    case kahn(graph) do
      {:ok, order} -> order
      {:error, cycle} -> raise ArgumentError, "graph contains a cycle: #{inspect(cycle)}"
    end
  end

  @doc """
  Ensures every node has a PE in `pes`.
  """
  @spec validate_pes(t(), map()) :: :ok | {:error, [error()]}
  def validate_pes(%__MODULE__{} = graph, pes) when is_map(pes) do
    missing =
      graph.nodes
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
    input_ports = for {node, port} <- graph.inputs, node == coord, do: port

    edge_ports =
      graph.edges
      |> Enum.flat_map(fn edge ->
        ports = []
        ports = if elem(edge.from, 0) == coord, do: [elem(edge.from, 1) | ports], else: ports
        ports = if elem(edge.to, 0) == coord, do: [elem(edge.to, 1) | ports], else: ports
        ports
      end)

    (input_ports ++ edge_ports) |> Enum.uniq()
  end

  @impl true
  def coords(%__MODULE__{nodes: nodes}), do: nodes

  @impl true
  def links(%__MODULE__{} = graph, :all), do: all_links(graph)
  def links(%__MODULE__{}, _direction), do: []

  @impl true
  def all_links(%__MODULE__{} = graph) do
    boundary =
      Enum.map(graph.inputs, fn {node, port} ->
        Link.new({{:input, node}, port}, {node, port})
      end)

    internal =
      Enum.map(graph.edges, fn edge ->
        Link.new(edge.from, edge.to, latency: edge.latency)
      end)

    boundary ++ internal
  end

  defp ensure_node!(graph, node) do
    unless node in graph.nodes do
      raise ArgumentError, "unknown node #{inspect(node)}"
    end
  end

  defp ensure_destination_free!(graph, endpoint) do
    taken? =
      endpoint in graph.inputs or Enum.any?(graph.edges, &(&1.to == endpoint))

    if taken? do
      raise ArgumentError, "duplicate destination port #{inspect(endpoint)}"
    end
  end

  defp unknown_node_errors(graph) do
    node_set = MapSet.new(graph.nodes)

    edge_unknown =
      Enum.flat_map(graph.edges, fn edge ->
        [elem(edge.from, 0), elem(edge.to, 0)]
        |> Enum.reject(&MapSet.member?(node_set, &1))
        |> Enum.map(&{:unknown_node, &1})
      end)

    input_unknown =
      graph.inputs
      |> Enum.map(&elem(&1, 0))
      |> Enum.reject(&MapSet.member?(node_set, &1))
      |> Enum.map(&{:unknown_node, &1})

    Enum.uniq(edge_unknown ++ input_unknown)
  end

  defp duplicate_destination_errors(graph) do
    destinations = graph.inputs ++ Enum.map(graph.edges, & &1.to)

    destinations
    |> Enum.frequencies()
    |> Enum.filter(fn {_dest, count} -> count > 1 end)
    |> Enum.map(fn {dest, _} -> {:duplicate_destination, dest} end)
  end

  defp latency_errors(graph) do
    graph.edges
    |> Enum.filter(fn edge -> not (is_integer(edge.latency) and edge.latency >= 1) end)
    |> Enum.map(fn edge -> {:invalid_latency, edge.latency} end)
  end

  defp cycle_errors(graph) do
    case kahn(graph) do
      {:ok, _} -> []
      {:error, cycle} -> [{:cycle, cycle}]
    end
  end

  defp kahn(graph) do
    index = graph.nodes |> Enum.with_index() |> Map.new()

    indegree =
      Enum.reduce(graph.nodes, %{}, fn node, acc -> Map.put(acc, node, 0) end)

    indegree =
      Enum.reduce(graph.edges, indegree, fn edge, acc ->
        Map.update!(acc, elem(edge.to, 0), &(&1 + 1))
      end)

    ready =
      graph.nodes
      |> Enum.filter(&(Map.get(indegree, &1) == 0))

    walk(graph, index, indegree, ready, [])
  end

  defp walk(_graph, _index, indegree, [], order) do
    if Enum.all?(indegree, fn {_n, d} -> d == 0 end) do
      {:ok, Enum.reverse(order)}
    else
      remaining =
        indegree
        |> Enum.filter(fn {_n, d} -> d > 0 end)
        |> Enum.map(&elem(&1, 0))

      {:error, remaining}
    end
  end

  defp walk(graph, index, indegree, ready, order) do
    [node | rest_ready] = Enum.sort_by(ready, &Map.fetch!(index, &1))
    indegree = Map.put(indegree, node, 0)

    {indegree, newly_ready} =
      Enum.reduce(outgoing(graph, node), {indegree, []}, fn edge, {deg, ready_acc} ->
        dest = elem(edge.to, 0)
        new_deg = Map.fetch!(deg, dest) - 1
        deg = Map.put(deg, dest, new_deg)

        if new_deg == 0 do
          {deg, [dest | ready_acc]}
        else
          {deg, ready_acc}
        end
      end)

    walk(graph, index, indegree, rest_ready ++ newly_ready, [node | order])
  end
end
