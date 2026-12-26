defmodule ExSystolic.Examples.Finance.ValuationTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.{Money, Valuation}

  doctest Valuation

  test "an empty holding is worth nothing, with or without a price" do
    holding = %{quantity: Money.zero(), multiplier: Money.d(1)}

    for price <- [nil, Money.d(10)] do
      assert Money.eq?(Valuation.market_value(holding, price), Money.zero())
    end
  end
end
