defmodule ExSystolic.Examples.Finance.Lifecycle do
  @moduledoc """
  Turns an expiry event into a cash settlement.

  The payout per underlying share is `max(settlement - strike, 0)`.
  Lifecycle does not know the position quantity.
  """

  alias ExSystolic.Examples.Finance.Money

  @spec settle(map()) :: {:ok, map()} | {:error, term()}
  def settle(%{settlement_price: price, strike: strike} = event) do
    price = Money.d(price)
    strike = Money.d(strike)
    intrinsic = Decimal.max(Decimal.sub(price, strike), Money.zero())

    {:ok,
     %{
       type: :settlement,
       payout_per_share: intrinsic,
       settlement_price: price,
       strike: strike,
       id: Map.get(event, :id)
     }}
  end

  def settle(event), do: {:error, {:invalid_expiry, event}}
end
