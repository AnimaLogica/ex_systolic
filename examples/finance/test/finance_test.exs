defmodule ExSystolic.Examples.FinanceTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.{Book, Money, Position}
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

      assert report.ignored == [
               %{reason: :duplicate, node: {:lifecycle, "AAPL_C50"}, port: :expiry, seq: 1}
             ]

      assert_dec(outputs(engine, {:realized, "AAPL_C50"}).realized, 2000)

      assert {:error, error} = run(engine, 4, [expiry("AAPL_C50", 2, 54)])
      assert {error.reason, error.details} == {:pe_error, :already_settled}
      assert_dec(outputs(engine, {:realized, "AAPL_C50"}).realized, 2000)
    end
  end

  test "the payout uses the strike of the contract" do
    for {strike, realized} <- [{50, 2000}, {40, 12_000}, {60, -2000}] do
      engine = start([%{@option | strike: strike}])
      {:ok, engine, _} = run(engine, 1, [trade("AAPL_C50", 1, :buy, 10, 2)])

      # A strike in the event is ignored.
      event = put_in(expiry("AAPL_C50", 1, 54).value[:strike], d(1))
      {:ok, engine, _} = run(engine, 2, [event])

      assert_dec(outputs(engine, {:realized, "AAPL_C50"}).realized, realized)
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
      assert {error.reason, error.details} == {:pe_error, :oversell}

      {:ok, engine, report} = run(engine, 2, [trade("AAPL", 1, :buy, 10, 50)])

      assert report.ignored == [
               %{reason: :duplicate, node: {:position, "AAPL"}, port: :trades, seq: 1}
             ]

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

    test "replaying a corrected trade from a checkpoint matches a clean run" do
      buy = [trade("AAPL", 1, :buy, 100, 50), price("AAPL", 1, 53)]
      wrong_sale = [trade("AAPL", 2, :sell, 40, 55)]
      right_sale = [trade("AAPL", 2, :sell, 40, 50)]
      later = [trade("AAPL", 3, :sell, 10, 60)]

      {:ok, checkpoint, _} = run(start([@equity]), 1, buy)

      finish = fn engine, sale ->
        {:ok, engine, _} = run(engine, 2, sale)
        {:ok, engine, _} = run(engine, 3, later)
        engine
      end

      wrong = finish.(checkpoint, wrong_sale)
      corrected = finish.(checkpoint, right_sale)

      {:ok, clean, _} = run(start([@equity]), 1, buy)
      clean = finish.(clean, right_sale)

      # 40 x (55 - 50) + 10 x (60 - 50), then the same with a sale at cost.
      assert_dec(outputs(wrong, {:realized, "AAPL"}).realized, 300)
      assert_dec(outputs(corrected, {:realized, "AAPL"}).realized, 100)
      assert_dec(outputs(corrected, :portfolio).total, 250)

      for node <- corrected.order do
        assert state(corrected, node) == state(clean, node)
        assert outputs(corrected, node) == outputs(clean, node)
      end
    end

    # Cash in and out plus the value still held gives the total P&L without an
    # average cost, so this does not repeat the calculation under test.
    test "the portfolio total equals net cash plus market value" do
      trades = [
        {"AAPL", :buy, 100, 50},
        {"AAPL", :sell, 40, 55},
        {"AAPL", :buy, 20, 58},
        {"AAPL", :sell, 30, 61},
        {"MSFT", :buy, 7, 20},
        {"MSFT", :sell, 7, 18},
        {"AAPL_C50", :buy, 10, 2},
        {"AAPL_C50", :sell, 4, 3}
      ]

      multipliers = %{"AAPL" => 1, "MSFT" => 1, "AAPL_C50" => 100}
      prices = %{"AAPL" => 53, "MSFT" => 25, "AAPL_C50" => 5}

      {updates, _seqs} =
        Enum.map_reduce(trades, %{}, fn {id, side, qty, price}, seqs ->
          seqs = Map.update(seqs, id, 1, &(&1 + 1))
          {trade(id, seqs[id], side, qty, price), seqs}
        end)

      marks = for {id, value} <- prices, do: price(id, 1, value)
      {:ok, engine, _} = run(start([@equity, @option, @other]), 1, updates ++ marks)

      expected =
        Enum.sum_by(trades, fn {id, side, qty, price} ->
          signed = if side == :buy, do: qty, else: -qty
          signed * multipliers[id] * (prices[id] - price)
        end)

      portfolio = outputs(engine, :portfolio)
      assert portfolio.unpriced == []

      # Average cost of AAPL: 100 at 50, less 40, plus 20 at 58 gives 80 at 52.
      # Realized: 40 x 5 + 30 x 9, 7 x (18 - 20), and 4 x 1 x 100.
      assert_dec(portfolio.realized, 200 + 270 - 14 + 400)
      # Unrealized: 50 x (53 - 52) and 6 x (5 - 2) x 100.
      assert_dec(portfolio.unrealized, 50 + 1800)
      assert_dec(portfolio.total, expected)
    end
  end
end
