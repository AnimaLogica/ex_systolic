defmodule ExSystolic.Examples.Finance.Valuation do
  @moduledoc """
  Values a holding at the current price.
  """

  alias ExSystolic.Examples.Finance.Money

  @doc """
  Returns quantity x price x multiplier.

  `holding` needs `:quantity` and `:multiplier`.  An empty holding is worth
  0 at any price.  An open one without a price is `:unpriced`.

  ## Examples

      iex> alias ExSystolic.Examples.Finance.Valuation
      iex> holding = %{quantity: Decimal.new(10), multiplier: Decimal.new(100)}
      iex> Valuation.market_value(holding, Decimal.new(3))
      Decimal.new("3000")
      iex> Valuation.market_value(holding, nil)
      :unpriced

  """
  @spec market_value(map(), term()) :: Decimal.t() | :unpriced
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
