defmodule ExSystolic.Examples.FinanceCoverageTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.{Book, Lifecycle, Money, Position, Valuation}
  alias ExSystolic.Examples.Finance.PE
  alias ExSystolic.Incremental

  defp d(v), do: Money.d(v)

  test "Money helpers accept floats and compare non-Decimal terms" do
    assert Decimal.equal?(Money.d(1.5), Decimal.from_float(1.5))
    assert Money.eq?(:unpriced, :unpriced)
    refute Money.eq?(:unpriced, :incomplete)
    assert Decimal.equal?(Money.zero(), d(0))
  end

  test "Lifecycle rejects an invalid expiry and prices an out-of-the-money call at zero" do
    assert {:error, {:invalid_expiry, %{}}} = Lifecycle.settle(%{}, d(50))

    {:ok, settlement} =
      Lifecycle.settle(%{id: :otm, settlement_price: d(40)}, d(50))

    assert Decimal.equal?(settlement.payout_per_share, d(0))
  end

  test "Lifecycle PE returns an error for an invalid expiry event" do
    assert {:error, {:invalid_expiry, %{bad: true}}} =
             PE.Lifecycle.update(d(50), %{expiry: [%{bad: true}]}, %{})
  end

  test "Valuation handles a missing holding, a flat book, and an unpriced open quantity" do
    assert Decimal.equal?(Valuation.market_value(nil, d(10)), d(0))

    holding = %{quantity: d(0), multiplier: d(1)}
    assert Decimal.equal?(Valuation.market_value(holding, nil), d(0))

    open = %{quantity: d(10), multiplier: d(1)}
    assert Valuation.market_value(open, nil) == :unpriced
    assert Decimal.equal?(Valuation.market_value(open, d(12)), d(120))
  end

  test "Position rejects invalid trades and settlements" do
    pos = Position.new(multiplier: 1)

    assert {:error, :invalid_quantity} =
             Position.apply_trade(pos, %{side: :buy, quantity: d(0), price: d(10)})

    assert {:error, :invalid_quantity} =
             Position.apply_trade(pos, %{side: :sell, quantity: d(-1), price: d(10)})

    for side <- [:buy, :sell] do
      assert {:error, :invalid_price} =
               Position.apply_trade(pos, %{side: side, quantity: d(1), price: d("-0.01")})
    end

    assert {:error, {:invalid_trade, %{side: :hold}}} =
             Position.apply_trade(pos, %{side: :hold})

    {:ok, bought} = Position.apply_trade(pos, %{side: :buy, quantity: d(5), price: d(10)})

    {:ok, settled} =
      Position.apply_settlement(bought, %{payout_per_share: d(2)})

    assert settled.settled?

    assert {:error, :settled_contract} =
             Position.apply_trade(settled, %{side: :buy, quantity: d(1), price: d(10)})

    assert {:error, :already_settled} =
             Position.apply_settlement(settled, %{payout_per_share: d(2)})

    assert {:error, {:invalid_settlement, %{}}} = Position.apply_settlement(bought, %{})

    assert {:error, :invalid_quantity} =
             Position.apply_events(pos, [%{side: :buy, quantity: d(0), price: d(1)}], [])

    assert {:error, {:invalid_settlement, %{}}} =
             Position.apply_events(bought, [], [%{}])
  end

  test "Book rejects an option without a strike" do
    assert_raise ArgumentError, ~s(option "OPT" has no :strike), fn ->
      Book.new([%{id: "OPT", kind: :option}])
    end
  end

  test "Book defaults multipliers and an invalid expiry fails the epoch" do
    {:ok, engine} =
      Book.new([%{id: "EQ", kind: :equity}, %{id: "OPT", kind: :option, strike: 50}])

    {:ok, engine, _} =
      Incremental.run_epoch(engine, %{
        epoch: 1,
        updates: [
          Book.event({:position, "EQ"}, :trades, 1, %{
            side: :buy,
            quantity: d(2),
            price: d(10)
          }),
          Book.event({:position, "OPT"}, :trades, 1, %{
            side: :buy,
            quantity: d(1),
            price: d(2)
          })
        ]
      })

    {:ok, equity} = Incremental.node_state(engine, {:position, "EQ"})
    {:ok, option} = Incremental.node_state(engine, {:position, "OPT"})
    assert Decimal.equal?(equity.cost_basis, d(20))
    assert Decimal.equal?(option.cost_basis, d(200))

    assert {:error, error} =
             Incremental.run_epoch(engine, %{
               epoch: 2,
               updates: [Book.event({:lifecycle, "OPT"}, :expiry, 1, %{bad: true})]
             })

    assert error.reason == :pe_error
  end
end
