defmodule ExSystolic.Examples.Finance.MoneyTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.Money

  doctest Money

  test "d/1 accepts every supported number format" do
    for value <- [3, "3", 3.0, Decimal.new(3)] do
      assert Decimal.equal?(Money.d(value), Decimal.new(3))
    end

    assert Decimal.equal?(Money.d(1.5), Decimal.new("1.5"))
  end

  test "eq?/2 compares terms that are not decimals exactly" do
    assert Money.eq?(:unpriced, :unpriced)
    refute Money.eq?(:unpriced, :incomplete)
  end
end
