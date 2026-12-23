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

  @type t :: %__MODULE__{}

  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    %__MODULE__{multiplier: Money.d(Keyword.get(opts, :multiplier, 1))}
  end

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
