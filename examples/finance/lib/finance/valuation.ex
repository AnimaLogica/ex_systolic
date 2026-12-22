defmodule ExSystolic.Examples.Finance.Valuation do
  @moduledoc """
  Marks a holding to market: quantity × price × multiplier.
  """

  alias ExSystolic.Examples.Finance.Money

  @spec market_value(map() | nil, term()) :: Decimal.t() | :unpriced
  def market_value(nil, _price), do: Money.zero()

  def market_value(%{quantity: quantity, multiplier: multiplier}, price) do
    quantity = Money.d(quantity)

    cond do
      Decimal.equal?(quantity, Money.zero()) ->
        Money.zero()

      is_nil(price) ->
        :unpriced

      true ->
        Money.mult(Money.mult(quantity, price), multiplier)
    end
  end
end
