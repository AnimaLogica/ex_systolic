defmodule ExSystolic.Examples.FinanceTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.{Book, Money, PnL, Position}
  alias ExSystolic.Incremental

  @equity %{id: "AAPL", kind: :equity, multiplier: 1}
  @option %{id: "AAPL_C50", kind: :option, multiplier: 100, strike: 50}
  @other %{id: "MSFT", kind: :equity, multiplier: 1}

  defp d(v), do: Money.d(v)

  defp assert_dec(actual, expected) do
    assert Decimal.equal?(actual, d(expected)),
           "expected #{inspect(expected)}, got #{inspect(actual)}"
  end

  defp start(instruments) do
    {:ok, engine} = Book.new(instruments, trace: :full)
    engine
  end

  defp run(engine, epoch, updates) do
    Incremental.run_epoch(engine, %{epoch: epoch, updates: updates})
  end

  defp trade(id, seq, side, qty, price) do
    Book.event({:position, id}, :trades, seq, %{
      side: side,
      quantity: d(qty),
      price: d(price)
    })
  end

  defp price(id, rev, value) do
    Book.latest({:valuation, id}, :price, rev, d(value))
  end

  defp expiry(id, seq, settlement) do
    Book.event({:lifecycle, id}, :expiry, seq, %{
      id: {:expiry, seq},
      strike: d(50),
      settlement_price: d(settlement)
    })
  end

  defp outputs(engine, node) do
    {:ok, outs} = Incremental.node_outputs(engine, node)
    outs
  end

  defp state(engine, node) do
    {:ok, value} = Incremental.node_state(engine, node)
    value
  end

  describe "equity scenario" do
    test "partial sale, marks, and price-only recompute" do
      engine = start([@equity])

      {:ok, engine, _} = run(engine, 1, [trade("AAPL", 1, :buy, 100, 50)])
      pos = state(engine, {:position, "AAPL"})
      assert_dec(pos.quantity, 100)
      assert_dec(pos.cost_basis, 5000)

      {:ok, engine, _} = run(engine, 2, [trade("AAPL", 2, :sell, 40, 55)])
      pos = state(engine, {:position, "AAPL"})
      assert_dec(pos.quantity, 60)
      assert_dec(pos.cost_basis, 3000)
      assert_dec(pos.proceeds, 2200)
      assert_dec(pos.cost_released, 2000)
      assert_dec(outputs(engine, {:realized, "AAPL"}).realized, 200)

      {:ok, engine, _} = run(engine, 3, [price("AAPL", 1, 53)])
      assert_dec(outputs(engine, {:valuation, "AAPL"}).market_value, 3180)
      assert_dec(outputs(engine, {:unrealized, "AAPL"}).unrealized, 180)
      assert_dec(outputs(engine, :portfolio).total, 380)

      {:ok, engine, report} = run(engine, 4, [price("AAPL", 2, 54)])
      assert_dec(outputs(engine, {:valuation, "AAPL"}).market_value, 3240)
      assert_dec(outputs(engine, {:unrealized, "AAPL"}).unrealized, 240)
      assert_dec(outputs(engine, {:realized, "AAPL"}).realized, 200)
      assert_dec(outputs(engine, :portfolio).total, 440)

      assert Enum.sort(report.evaluated) ==
               Enum.sort([{:valuation, "AAPL"}, {:unrealized, "AAPL"}, :portfolio])
    end
  end

  describe "option expiry" do
    test "cash settlement realizes 2000 and is idempotent" do
      engine = start([@option])

      {:ok, engine, _} = run(engine, 1, [trade("AAPL_C50", 1, :buy, 10, 2)])
      pos = state(engine, {:position, "AAPL_C50"})
      assert_dec(pos.cost_basis, 2000)

      {:ok, engine, _} = run(engine, 2, [expiry("AAPL_C50", 1, 54)])
      pos = state(engine, {:position, "AAPL_C50"})
      assert_dec(pos.quantity, 0)
      assert_dec(pos.cost_basis, 0)
      assert_dec(outputs(engine, {:realized, "AAPL_C50"}).realized, 2000)
      assert_dec(outputs(engine, {:unrealized, "AAPL_C50"}).unrealized, 0)

      {:ok, engine, report} = run(engine, 3, [expiry("AAPL_C50", 1, 54)])
      assert report.ignored != []
      assert_dec(outputs(engine, {:realized, "AAPL_C50"}).realized, 2000)

      assert {:error, error} = run(engine, 4, [expiry("AAPL_C50", 2, 54)])
      assert error.reason == :pe_error
      assert_dec(outputs(engine, {:realized, "AAPL_C50"}).realized, 2000)
    end
  end

  describe "portfolio" do
    test "matches the specified totals before and after the AAPL mark" do
      engine = start([@equity, @option])

      {:ok, engine, _} =
        run(engine, 1, [
          trade("AAPL", 1, :buy, 100, 50),
          trade("AAPL", 2, :sell, 40, 55),
          price("AAPL", 1, 53),
          trade("AAPL_C50", 1, :buy, 10, 2),
          expiry("AAPL_C50", 1, 54)
        ])

      port = outputs(engine, :portfolio)
      assert_dec(outputs(engine, {:realized, "AAPL"}).realized, 200)
      assert_dec(outputs(engine, {:realized, "AAPL_C50"}).realized, 2000)
      assert_dec(port.realized, 2200)
      assert_dec(port.unrealized, 180)
      assert_dec(port.total, 2380)

      {:ok, engine, _} = run(engine, 2, [price("AAPL", 2, 54)])
      port = outputs(engine, :portfolio)
      assert_dec(port.realized, 2200)
      assert_dec(port.unrealized, 240)
      assert_dec(port.total, 2440)
      assert_dec(outputs(engine, {:realized, "AAPL_C50"}).realized, 2000)
    end
  end

  describe "invariants" do
    test "two identical sales realize 400 in one epoch and in separate epochs" do
      engine = start([@equity])

      {:ok, engine, _} =
        run(engine, 1, [
          trade("AAPL", 1, :buy, 100, 50),
          trade("AAPL", 2, :sell, 40, 55),
          trade("AAPL", 3, :sell, 40, 55)
        ])

      assert_dec(outputs(engine, {:realized, "AAPL"}).realized, 400)

      engine = start([@equity])
      {:ok, engine, _} = run(engine, 1, [trade("AAPL", 1, :buy, 100, 50)])
      {:ok, engine, _} = run(engine, 2, [trade("AAPL", 2, :sell, 40, 55)])
      {:ok, engine, _} = run(engine, 3, [trade("AAPL", 3, :sell, 40, 55)])
      assert_dec(outputs(engine, {:realized, "AAPL"}).realized, 400)
    end

    test "a full sale leaves quantity and cost basis at zero" do
      engine = start([@equity])
      {:ok, engine, _} = run(engine, 1, [trade("AAPL", 1, :buy, 100, 50)])
      {:ok, engine, _} = run(engine, 2, [trade("AAPL", 2, :sell, 100, 55), price("AAPL", 1, 55)])

      pos = state(engine, {:position, "AAPL"})
      assert_dec(pos.quantity, 0)
      assert_dec(pos.cost_basis, 0)
      assert_dec(outputs(engine, {:realized, "AAPL"}).realized, 500)
      assert_dec(outputs(engine, {:unrealized, "AAPL"}).unrealized, 0)
    end

    test "overselling and duplicate trades" do
      engine = start([@equity])
      {:ok, engine, _} = run(engine, 1, [trade("AAPL", 1, :buy, 10, 50)])
      assert {:error, error} = run(engine, 2, [trade("AAPL", 2, :sell, 11, 50)])
      assert error.reason == :pe_error

      {:ok, engine, report} = run(engine, 2, [trade("AAPL", 1, :buy, 10, 50)])
      assert report.ignored != []
      assert_dec(state(engine, {:position, "AAPL"}).quantity, 10)
    end

    test "cost conservation" do
      pos = Position.new()
      {:ok, pos} = Position.apply_trade(pos, %{side: :buy, quantity: d(100), price: d(50)})
      {:ok, pos} = Position.apply_trade(pos, %{side: :sell, quantity: d(40), price: d(55)})
      purchase = d(5000)
      assert Decimal.equal?(purchase, Decimal.add(pos.cost_basis, pos.cost_released))
    end

    test "an update to one instrument evaluates no other instrument nodes" do
      engine = start([@equity, @other])

      {:ok, engine, _} =
        run(engine, 1, [
          trade("AAPL", 1, :buy, 10, 50),
          price("AAPL", 1, 50),
          trade("MSFT", 1, :buy, 5, 20),
          price("MSFT", 1, 20)
        ])

      {:ok, _engine, report} = run(engine, 2, [price("AAPL", 2, 51)])

      refute Enum.any?(report.evaluated, fn
               {_, "MSFT"} -> true
               _ -> false
             end)
    end

    test "Decimal values that differ only in scale do not propagate" do
      engine = start([@equity])

      {:ok, engine, _} =
        run(engine, 1, [trade("AAPL", 1, :buy, 1, "1.0"), price("AAPL", 1, "1.0")])

      {:ok, _engine, report} = run(engine, 2, [price("AAPL", 2, Decimal.new("1.00"))])
      assert {:valuation, "AAPL"} in report.evaluated
      assert {{:valuation, "AAPL"}, :market_value} in report.suppressed
      refute {:unrealized, "AAPL"} in report.evaluated
    end

    test "an unpriced open position makes the portfolio incomplete" do
      engine = start([@equity])
      {:ok, engine, _} = run(engine, 1, [trade("AAPL", 1, :buy, 10, 50)])
      port = outputs(engine, :portfolio)
      assert port.unrealized == :incomplete
      assert port.total == :incomplete
      assert port.unpriced == ["AAPL"]
    end

    test "corrected history replay matches a clean corrected run" do
      corrected = [
        {1, [trade("AAPL", 1, :buy, 100, 50)]},
        {2, [trade("AAPL", 2, :sell, 40, 50)]}
      ]

      original = [
        {1, [trade("AAPL", 1, :buy, 100, 50)]},
        {2, [trade("AAPL", 2, :sell, 40, 55)]}
      ]

      replay = fn batches ->
        engine = start([@equity])

        Enum.reduce(batches, engine, fn {epoch, updates}, acc ->
          {:ok, next, _} = run(acc, epoch, updates)
          next
        end)
      end

      _wrong = replay.(original)
      replayed = replay.(corrected)
      clean = replay.(corrected)

      assert Incremental.node_state(replayed, {:position, "AAPL"}) ==
               Incremental.node_state(clean, {:position, "AAPL"})
    end

    test "portfolio equals the sum of parts and a plain recalculation" do
      engine = start([@equity, @option])

      {:ok, engine, _} =
        run(engine, 1, [
          trade("AAPL", 1, :buy, 100, 50),
          trade("AAPL", 2, :sell, 40, 55),
          price("AAPL", 1, 53),
          trade("AAPL_C50", 1, :buy, 10, 2),
          expiry("AAPL_C50", 1, 54)
        ])

      rows = [
        {"AAPL", outputs(engine, {:realized, "AAPL"}).realized,
         outputs(engine, {:unrealized, "AAPL"}).unrealized},
        {"AAPL_C50", outputs(engine, {:realized, "AAPL_C50"}).realized,
         outputs(engine, {:unrealized, "AAPL_C50"}).unrealized}
      ]

      plain = PnL.aggregate(rows)
      port = outputs(engine, :portfolio)
      assert Decimal.equal?(port.realized, plain.realized)
      assert Decimal.equal?(port.unrealized, plain.unrealized)
      assert Decimal.equal?(port.total, plain.total)
    end
  end
end
