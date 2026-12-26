defmodule ExSystolic.Examples.Finance.Position do
  @moduledoc """
  Pure average-cost, long-only position transitions.

  Quantity is in contracts or shares.  Cost basis, proceeds and cost
  released are money amounts.  Selling more than is held is an error.
  A quantity must be positive, and a price must not be negative.
  A trade on a settled contract is an error.  Settling an already
  settled contract is an error.
  """

  alias ExSystolic.Examples.Finance.Money

  defstruct quantity: Decimal.new(0),
            cost_basis: Decimal.new(0),
            proceeds: Decimal.new(0),
            cost_released: Decimal.new(0),
            multiplier: Decimal.new(1),
            settled?: false

  @typedoc """
  A position in one instrument.

  - `:quantity` -- shares or contracts held
  - `:cost_basis` -- cost of the quantity still held
  - `:proceeds` -- money received from sales and settlement
  - `:cost_released` -- cost of what was sold or settled
  - `:multiplier` -- shares for each unit of quantity: 1 for a share,
    usually 100 for an option contract
  - `:settled?` -- true after expiry.  No trade is accepted then.

  `cost_basis + cost_released` is the total cost of all purchases.
  """
  @type t :: %__MODULE__{
          quantity: Decimal.t(),
          cost_basis: Decimal.t(),
          proceeds: Decimal.t(),
          cost_released: Decimal.t(),
          multiplier: Decimal.t(),
          settled?: boolean()
        }

  @doc """
  Returns an empty position.

  ## Options

  - `:multiplier` -- default 1
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    %__MODULE__{multiplier: Money.d(Keyword.get(opts, :multiplier, 1))}
  end

  @doc """
  Applies a trade.

  `trade` needs `:side` (`:buy` or `:sell`), `:quantity`, and `:price` for
  one share.  A sale releases cost in proportion to the quantity sold.

  Errors: `:invalid_quantity`, `:invalid_price`, `:oversell`,
  `:settled_contract`, and `{:invalid_trade, trade}`.

  ## Examples

      iex> alias ExSystolic.Examples.Finance.Position
      iex> {:ok, position} = Position.apply_trade(Position.new(), %{side: :buy, quantity: 100, price: 50})
      iex> {:ok, position} = Position.apply_trade(position, %{side: :sell, quantity: 40, price: 55})
      iex> {position.quantity, position.cost_basis, position.proceeds, position.cost_released}
      {Decimal.new("60"), Decimal.new("3000"), Decimal.new("2200"), Decimal.new("2000")}
      iex> Position.apply_trade(position, %{side: :sell, quantity: 61, price: 55})
      {:error, :oversell}

  """
  @spec apply_trade(t(), map()) :: {:ok, t()} | {:error, term()}
  def apply_trade(%__MODULE__{settled?: true}, _trade), do: {:error, :settled_contract}

  def apply_trade(%__MODULE__{} = pos, %{side: :buy, quantity: qty, price: price}) do
    qty = Money.d(qty)
    price = Money.d(price)

    with :ok <- check_amounts(qty, price) do
      cost = Money.mult(Money.mult(qty, price), pos.multiplier)

      {:ok,
       %{
         pos
         | quantity: Money.add(pos.quantity, qty),
           cost_basis: Money.add(pos.cost_basis, cost)
       }}
    end
  end

  def apply_trade(%__MODULE__{} = pos, %{side: :sell, quantity: qty, price: price}) do
    qty = Money.d(qty)
    price = Money.d(price)

    with :ok <- check_amounts(qty, price),
         :ok <- check_holding(pos, qty) do
      released = average_cost(pos, qty)
      proceeds = Money.mult(Money.mult(qty, price), pos.multiplier)

      {:ok,
       %{
         pos
         | quantity: Money.sub(pos.quantity, qty),
           cost_basis: Money.sub(pos.cost_basis, released),
           proceeds: Money.add(pos.proceeds, proceeds),
           cost_released: Money.add(pos.cost_released, released)
       }}
    end
  end

  def apply_trade(_pos, trade), do: {:error, {:invalid_trade, trade}}

  defp check_amounts(qty, price) do
    cond do
      Decimal.compare(qty, Money.zero()) != :gt -> {:error, :invalid_quantity}
      Decimal.compare(price, Money.zero()) == :lt -> {:error, :invalid_price}
      true -> :ok
    end
  end

  defp check_holding(pos, qty) do
    if Decimal.compare(qty, pos.quantity) == :gt, do: {:error, :oversell}, else: :ok
  end

  @doc """
  Closes the position at `:payout_per_share` from the settlement.

  Errors: `:already_settled` and `{:invalid_settlement, settlement}`.
  """
  @spec apply_settlement(t(), map()) :: {:ok, t()} | {:error, term()}
  def apply_settlement(%__MODULE__{settled?: true}, _event), do: {:error, :already_settled}

  def apply_settlement(%__MODULE__{} = pos, %{payout_per_share: payout}) do
    payout = Money.d(payout)
    proceeds = Money.mult(Money.mult(pos.quantity, payout), pos.multiplier)
    released = pos.cost_basis

    {:ok,
     %{
       pos
       | quantity: Money.zero(),
         cost_basis: Money.zero(),
         proceeds: Money.add(pos.proceeds, proceeds),
         cost_released: Money.add(pos.cost_released, released),
         settled?: true
     }}
  end

  def apply_settlement(_pos, event), do: {:error, {:invalid_settlement, event}}

  @doc """
  Applies trades, then settlements, each in list order.

  Returns the first error, if any.
  """
  @spec apply_events(t(), [map()], [map()]) :: {:ok, t()} | {:error, term()}
  def apply_events(pos, trades, settlements) do
    with {:ok, pos} <- Enum.reduce_while(trades, {:ok, pos}, &reduce_trade/2),
         {:ok, pos} <- Enum.reduce_while(settlements, {:ok, pos}, &reduce_settlement/2) do
      {:ok, pos}
    end
  end

  defp reduce_trade(trade, {:ok, pos}) do
    case apply_trade(pos, trade) do
      {:ok, next} -> {:cont, {:ok, next}}
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp reduce_settlement(event, {:ok, pos}) do
    case apply_settlement(pos, event) do
      {:ok, next} -> {:cont, {:ok, next}}
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp average_cost(%{quantity: quantity, cost_basis: basis}, qty) do
    if Decimal.equal?(quantity, Money.zero()) do
      Money.zero()
    else
      basis |> Decimal.mult(qty) |> Decimal.div(quantity)
    end
  end
end
