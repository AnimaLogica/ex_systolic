defmodule ExSystolic.Examples.Finance.Book do
  @moduledoc """
  Builds and runs the finance dependency graph on public ExSystolic APIs.

  An option needs a `:strike`.  It belongs to the contract, so it is set
  once here and is not part of an expiry event.
  """

  alias ExSystolic.Examples.Finance.PE
  alias ExSystolic.Incremental
  alias ExSystolic.Space.Graph

  @type instrument :: %{
          required(:id) => String.t(),
          required(:kind) => :equity | :option,
          optional(:multiplier) => term(),
          optional(:strike) => term()
        }

  @spec new([instrument()], keyword()) :: {:ok, Incremental.t()} | {:error, term()}
  def new(instruments, opts \\ []) do
    {graph, pes} = build(instruments)
    Incremental.new(graph, pes, opts)
  end

  @doc """
  Returns the graph and its PEs.

  Raises `ArgumentError` if an option has no strike.
  """
  @spec build([instrument()]) :: {Graph.t(), map()}
  def build(instruments) do
    ids = Enum.map(instruments, & &1.id)

    {graph, pes} =
      Enum.reduce(instruments, {Graph.new(), %{}}, fn instrument, {graph, pes} ->
        add_instrument(graph, pes, instrument)
      end)

    graph = Graph.add_node(graph, :portfolio)

    graph =
      Enum.reduce(ids, graph, fn id, acc ->
        acc
        |> Graph.connect({{:realized, id}, :realized}, {:portfolio, {:realized, id}})
        |> Graph.connect({{:unrealized, id}, :unrealized}, {:portfolio, {:unrealized, id}})
      end)

    pes = Map.put(pes, :portfolio, {PE.Portfolio, instruments: ids})
    {graph, pes}
  end

  defp add_instrument(graph, pes, %{id: id, kind: kind} = instrument) do
    multiplier = Map.get(instrument, :multiplier, if(kind == :option, do: 100, else: 1))

    position = {:position, id}
    valuation = {:valuation, id}
    realized = {:realized, id}
    unrealized = {:unrealized, id}

    graph =
      graph
      |> Graph.add_node(position)
      |> Graph.add_node(valuation)
      |> Graph.add_node(realized)
      |> Graph.add_node(unrealized)
      |> Graph.add_input(position, :trades)
      |> Graph.add_input(valuation, :price)
      |> Graph.connect({position, :holding}, {valuation, :holding})
      |> Graph.connect({position, :proceeds}, {realized, :proceeds})
      |> Graph.connect({position, :cost_released}, {realized, :cost_released})
      |> Graph.connect({position, :cost_basis}, {unrealized, :cost_basis})
      |> Graph.connect({valuation, :market_value}, {unrealized, :market_value})

    pes =
      pes
      |> Map.put(position, {PE.Position, multiplier: multiplier})
      |> Map.put(valuation, PE.Valuation)
      |> Map.put(realized, PE.Realized)
      |> Map.put(unrealized, PE.Unrealized)

    if kind == :option do
      lifecycle = {:lifecycle, id}

      graph =
        graph
        |> Graph.add_node(lifecycle)
        |> Graph.add_input(lifecycle, :expiry)
        |> Graph.connect({lifecycle, :settlements}, {position, :settlements})

      {graph, Map.put(pes, lifecycle, {PE.Lifecycle, strike: strike!(instrument)})}
    else
      {graph, pes}
    end
  end

  defp strike!(%{strike: strike}) when not is_nil(strike), do: strike

  defp strike!(%{id: id}) do
    raise ArgumentError, "option #{inspect(id)} has no :strike"
  end

  @spec latest(term(), term(), pos_integer(), term()) :: map()
  def latest(node, port, revision, value) do
    %{type: :latest, node: node, port: port, revision: revision, value: value}
  end

  @spec event(term(), term(), pos_integer(), term()) :: map()
  def event(node, port, seq, value) do
    %{type: :event, node: node, port: port, seq: seq, value: value}
  end
end
