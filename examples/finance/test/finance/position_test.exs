defmodule ExSystolic.Examples.Finance.PositionTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.{Money, Position}
  alias ExSystolic.Examples.Finance.PE

  doctest Position

  defp trade(side, quantity, price), do: %{side: side, quantity: quantity, price: price}

  defp bought do
    {:ok, position} = Position.apply_trade(Position.new(), trade(:buy, 5, 10))
    position
  end

  defp settled do
    {:ok, position} = Position.apply_settlement(bought(), %{payout_per_share: 2})
    position
  end

  test "a quantity must be positive" do
    for side <- [:buy, :sell], quantity <- [0, -1] do
      assert Position.apply_trade(bought(), trade(side, quantity, 10)) ==
               {:error, :invalid_quantity}
    end
  end

  test "a price must not be negative, but may be zero" do
    for side <- [:buy, :sell] do
      assert Position.apply_trade(bought(), trade(side, 1, "-0.01")) == {:error, :invalid_price}
      assert {:ok, _position} = Position.apply_trade(bought(), trade(side, 1, 0))
    end
  end

  test "an unknown side is rejected" do
    trade = trade(:hold, 1, 1)
    assert Position.apply_trade(bought(), trade) == {:error, {:invalid_trade, trade}}
  end

  test "settlement closes the position and moves its cost" do
    position = settled()
    assert position.settled?
    assert Money.eq?(position.quantity, Money.zero())
    assert Money.eq?(position.cost_basis, Money.zero())
    assert Money.eq?(position.proceeds, Money.d(10))
    assert Money.eq?(position.cost_released, Money.d(50))
  end

  test "a settled position accepts no trade and no second settlement" do
    assert Position.apply_trade(settled(), trade(:buy, 1, 10)) == {:error, :settled_contract}

    assert Position.apply_settlement(settled(), %{payout_per_share: 2}) ==
             {:error, :already_settled}
  end

  test "a settlement without a payout is rejected" do
    assert Position.apply_settlement(bought(), %{}) == {:error, {:invalid_settlement, %{}}}
  end

  test "apply_events returns the first error" do
    assert Position.apply_events(bought(), [trade(:sell, 6, 1), trade(:buy, 0, 1)], []) ==
             {:error, :oversell}

    assert Position.apply_events(bought(), [], [%{}]) == {:error, {:invalid_settlement, %{}}}
  end

  test "holdings that differ only in decimal scale are equal" do
    holding = %{quantity: Money.d("10"), multiplier: Money.d("1"), settled?: false}
    rescaled = %{holding | quantity: Money.d("10.0000"), multiplier: Money.d("1.0")}

    assert PE.Position.compare(:holding, holding, rescaled)
    refute PE.Position.compare(:holding, holding, %{holding | quantity: Money.d("10.1")})
    refute PE.Position.compare(:holding, holding, %{holding | multiplier: Money.d(100)})
    refute PE.Position.compare(:holding, holding, %{holding | settled?: true})
  end
end
