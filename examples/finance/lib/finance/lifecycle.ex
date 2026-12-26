defmodule ExSystolic.Examples.Finance.Lifecycle do
  @moduledoc """
  Turns an expiry event into a cash settlement.

  The payout per underlying share is `max(settlement - strike, 0)`.
  The strike is a term of the contract, so the caller supplies it and an
  event cannot change it.  Lifecycle does not know the position quantity.
  """

  alias ExSystolic.Examples.Finance.Money

  @doc """
  Returns the settlement for an expiry.

  `event` needs a `:settlement_price`, the price of the underlying at
  expiry.  Its `:id`, if any, is copied to the settlement.  Any other event
  returns `{:error, {:invalid_expiry, event}}`.

  ## Examples

      iex> alias ExSystolic.Examples.Finance.Lifecycle
      iex> {:ok, settlement} = Lifecycle.settle(%{id: 1, settlement_price: 54}, 50)
      iex> settlement.payout_per_share
      Decimal.new("4")

  """
  @spec settle(map(), term()) :: {:ok, map()} | {:error, term()}
  def settle(%{settlement_price: price} = event, strike) do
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

  def settle(event, _strike), do: {:error, {:invalid_expiry, event}}
end
