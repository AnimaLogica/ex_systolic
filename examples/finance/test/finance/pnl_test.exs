defmodule ExSystolic.Examples.Finance.PnLTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.PnL

  doctest PnL

  test "a missing amount is an error, not zero" do
    assert_raise FunctionClauseError, fn -> PnL.realized(nil, Decimal.new(0)) end
    assert_raise FunctionClauseError, fn -> PnL.unrealized(Decimal.new(0), nil) end
    assert_raise FunctionClauseError, fn -> PnL.aggregate([{"A", nil, Decimal.new(0)}]) end
  end

  test "unpriced instruments are listed in input order" do
    zero = Decimal.new(0)
    rows = [{"C", zero, :unpriced}, {"B", zero, zero}, {"A", zero, :unpriced}]
    assert PnL.aggregate(rows).unpriced == ["C", "A"]
  end
end
