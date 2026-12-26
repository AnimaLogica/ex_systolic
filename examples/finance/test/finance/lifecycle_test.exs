defmodule ExSystolic.Examples.Finance.LifecycleTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.{Lifecycle, Money, PE}

  doctest Lifecycle

  test "an option that expires below the strike pays nothing" do
    {:ok, settlement} = Lifecycle.settle(%{id: :otm, settlement_price: 40}, 50)
    assert Money.eq?(settlement.payout_per_share, Money.zero())
    assert settlement.id == :otm
  end

  test "an event without a settlement price is rejected" do
    assert Lifecycle.settle(%{id: 1}, 50) == {:error, {:invalid_expiry, %{id: 1}}}
  end

  test "the PE returns settlements in order" do
    events = for {id, price} <- [a: 54, b: 60], do: %{id: id, settlement_price: price}
    {:ok, 50, %{settlements: settlements}} = PE.Lifecycle.update(50, %{expiry: events}, %{})
    assert Enum.map(settlements, & &1.id) == [:a, :b]
  end

  test "the PE rejects the batch if one event is invalid" do
    events = [%{settlement_price: 54}, %{bad: true}]

    assert PE.Lifecycle.update(50, %{expiry: events}, %{}) ==
             {:error, {:invalid_expiry, %{bad: true}}}
  end
end
