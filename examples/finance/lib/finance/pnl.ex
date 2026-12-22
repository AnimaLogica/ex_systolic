defmodule ExSystolic.Examples.Finance.PnL do
  @moduledoc """
  Realized and unrealized P&L, plus portfolio aggregation.
  """

  alias ExSystolic.Examples.Finance.Money

  @spec realized(term(), term()) :: Decimal.t()
  def realized(proceeds, cost_released) do
    Money.sub(Money.d(proceeds || 0), Money.d(cost_released || 0))
  end

  @spec unrealized(term(), term()) :: Decimal.t() | :unpriced
  def unrealized(_cost_basis, :unpriced), do: :unpriced

  def unrealized(cost_basis, market_value) do
    Money.sub(Money.d(market_value || 0), Money.d(cost_basis || 0))
  end

  @spec aggregate([{term(), term(), term()}]) :: map()
  def aggregate(rows) do
    {realized, unrealized, unpriced} =
      Enum.reduce(rows, {Money.zero(), Money.zero(), []}, fn {id, real, unreal},
                                                             {real_acc, unreal_acc, missing} ->
        real_acc = Money.add(real_acc, Money.d(real || 0))

        case unreal do
          :unpriced -> {real_acc, unreal_acc, missing ++ [id]}
          value -> {real_acc, Money.add(unreal_acc, Money.d(value || 0)), missing}
        end
      end)

    if unpriced == [] do
      %{
        realized: realized,
        unrealized: unrealized,
        total: Money.add(realized, unrealized),
        unpriced: []
      }
    else
      %{
        realized: realized,
        unrealized: :incomplete,
        total: :incomplete,
        unpriced: unpriced
      }
    end
  end
end
