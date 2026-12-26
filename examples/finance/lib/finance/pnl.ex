defmodule ExSystolic.Examples.Finance.PnL do
  @moduledoc """
  Realized and unrealized profit and loss (P&L), and portfolio totals.
  """

  alias ExSystolic.Examples.Finance.Money

  @typedoc "Unrealized P&L, or `:unpriced` for an open position without a price."
  @type unrealized :: Decimal.t() | :unpriced

  @typedoc """
  Portfolio totals.

  - `:realized` -- sum of realized P&L
  - `:unrealized`, `:total` -- sums, or `:incomplete` if any instrument is
    unpriced
  - `:unpriced` -- IDs of the unpriced instruments, in input order
  """
  @type totals :: %{
          realized: Decimal.t(),
          unrealized: Decimal.t() | :incomplete,
          total: Decimal.t() | :incomplete,
          unpriced: [term()]
        }

  @doc """
  Returns proceeds minus the cost of what was sold or settled.

  ## Examples

      iex> alias ExSystolic.Examples.Finance.PnL
      iex> PnL.realized(Decimal.new(2200), Decimal.new(2000))
      Decimal.new("200")

  """
  @spec realized(Decimal.t(), Decimal.t()) :: Decimal.t()
  def realized(proceeds, cost_released), do: Money.sub(proceeds, cost_released)

  @doc """
  Returns market value minus the cost of what is still held.

  ## Examples

      iex> alias ExSystolic.Examples.Finance.PnL
      iex> PnL.unrealized(Decimal.new(3000), Decimal.new(3180))
      Decimal.new("180")
      iex> PnL.unrealized(Decimal.new(3000), :unpriced)
      :unpriced

  """
  @spec unrealized(Decimal.t(), Decimal.t() | :unpriced) :: unrealized()
  def unrealized(_cost_basis, :unpriced), do: :unpriced
  def unrealized(cost_basis, market_value), do: Money.sub(market_value, cost_basis)

  @doc """
  Adds up `{id, realized, unrealized}` rows.  See `t:totals/0`.

  ## Examples

      iex> alias ExSystolic.Examples.Finance.PnL
      iex> rows = [{"A", Decimal.new(200), Decimal.new(180)}, {"B", Decimal.new(5), :unpriced}]
      iex> PnL.aggregate(rows)
      %{realized: Decimal.new(205), unrealized: :incomplete, total: :incomplete, unpriced: ["B"]}

  """
  @spec aggregate([{term(), Decimal.t(), unrealized()}]) :: totals()
  def aggregate(rows) do
    realized = rows |> Enum.map(&elem(&1, 1)) |> sum()

    case for {id, _realized, :unpriced} <- rows, do: id do
      [] ->
        unrealized = rows |> Enum.map(&elem(&1, 2)) |> sum()
        total = Money.add(realized, unrealized)
        %{realized: realized, unrealized: unrealized, total: total, unpriced: []}

      unpriced ->
        %{realized: realized, unrealized: :incomplete, total: :incomplete, unpriced: unpriced}
    end
  end

  defp sum(amounts), do: Enum.reduce(amounts, Money.zero(), &Money.add(&2, &1))
end
