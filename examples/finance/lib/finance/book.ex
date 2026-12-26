defmodule ExSystolic.Examples.Finance.Book do
  @moduledoc """
  Builds and runs the finance dependency graph on public ExSystolic APIs.

  An option needs a `:strike`.  It belongs to the contract, so it is set
  once here and is not part of an expiry event.
  """

  alias ExSystolic.Examples.Finance.PE
  alias ExSystolic.Incremental
  alias ExSystolic.Space.Graph

  @typedoc """
  An instrument.

  - `:id` -- unique name, used in node IDs
  - `:kind` -- `:equity` or `:option`
  - `:multiplier` -- default 1 for an equity and 100 for an option
  - `:strike` -- required for an option
  """
  @type instrument :: %{
          required(:id) => String.t(),
          required(:kind) => :equity | :option,
          optional(:multiplier) => term(),
          optional(:strike) => term()
        }

  @doc """
  Builds an engine for a list of instruments.

  `opts` go to `ExSystolic.Incremental.new/3`.

  ## Examples

      iex> alias ExSystolic.Examples.Finance.Book
      iex> alias ExSystolic.Incremental
      iex> {:ok, engine} = Book.new([%{id: "AAPL", kind: :equity}])
      iex> updates = [
      ...>   Book.event({:position, "AAPL"}, :trades, 1, %{side: :buy, quantity: 100, price: 50}),
      ...>   Book.latest({:valuation, "AAPL"}, :price, 1, 53)
      ...> ]
      iex> {:ok, engine, _report} = Incremental.run_epoch(engine, %{epoch: 1, updates: updates})
      iex> {:ok, %{total: total}} = Incremental.node_outputs(engine, :portfolio)
      iex> total
      Decimal.new("300")

  """
  @spec new([instrument()], keyword()) :: {:ok, Incremental.t()} | {:error, term()}
  def new(instruments, opts \\ []) do
    {graph, pes} = build(instruments)
    Incremental.new(graph, pes, opts)
  end

  @doc """
  Returns the graph and its PEs.

  | Node | External input |
  | --- | --- |
  | `{:position, id}` | `:trades` events |
  | `{:valuation, id}` | `:price` latest value |
  | `{:lifecycle, id}`, options only | `:expiry` events |
  | `{:realized, id}`, `{:unrealized, id}`, `:portfolio` | none |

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

  @doc "Builds a `:latest` update for `ExSystolic.Incremental.run_epoch/2`."
  @spec latest(term(), term(), pos_integer(), term()) :: map()
  def latest(node, port, revision, value) do
    %{type: :latest, node: node, port: port, revision: revision, value: value}
  end

  @doc "Builds an `:event` update for `ExSystolic.Incremental.run_epoch/2`."
  @spec event(term(), term(), pos_integer(), term()) :: map()
  def event(node, port, seq, value) do
    %{type: :event, node: node, port: port, seq: seq, value: value}
  end
end
