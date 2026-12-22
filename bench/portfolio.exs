# Portfolio incremental vs full recalculation.
# Run from examples/finance so Decimal and the finance modules are available:
#
#   cd examples/finance && mix run ../../bench/portfolio.exs

alias ExSystolic.Examples.Finance.{Book, Money, PnL, Position, Valuation}
alias ExSystolic.Incremental

d = &Money.d/1
ids = for i <- 1..25, do: "I#{i}"
instruments = Enum.map(ids, &%{id: &1, kind: :equity, multiplier: 1})
{:ok, engine} = Book.new(instruments)

setup =
  Enum.flat_map(ids, fn id ->
    [
      Book.event({:position, id}, :trades, 1, %{side: :buy, quantity: d.(10), price: d.(10)}),
      Book.latest({:valuation, id}, :price, 1, d.(11))
    ]
  end)

{:ok, engine, _} = Incremental.run_epoch(engine, %{epoch: 1, updates: setup})

full = fn prices ->
  Enum.reduce(ids, Money.zero(), fn id, acc ->
    pos = Position.new()
    {:ok, pos} = Position.apply_trade(pos, %{side: :buy, quantity: d.(10), price: d.(10)})
    mv = Valuation.market_value(%{quantity: pos.quantity, multiplier: pos.multiplier}, prices[id])
    unreal = PnL.unrealized(pos.cost_basis, mv)
    Decimal.add(acc, unreal)
  end)
end

jobs = %{
  "one_price_incremental" => fn ->
    Incremental.run_epoch(engine, %{
      epoch: 2,
      updates: [Book.latest({:valuation, "I1"}, :price, 2, d.(12))]
    })
  end,
  "one_price_full" => fn ->
    prices = Map.new(ids, &{&1, if(&1 == "I1", do: d.(12), else: d.(11))})
    full.(prices)
  end,
  "many_prices_incremental" => fn ->
    updates =
      ids
      |> Enum.take(10)
      |> Enum.map(&Book.latest({:valuation, &1}, :price, 2, d.(12)))

    Incremental.run_epoch(engine, %{epoch: 2, updates: updates})
  end,
  "one_trade_incremental" => fn ->
    Incremental.run_epoch(engine, %{
      epoch: 2,
      updates: [
        Book.event({:position, "I1"}, :trades, 2, %{side: :sell, quantity: d.(1), price: d.(12)})
      ]
    })
  end,
  "full_reprice_incremental" => fn ->
    updates = Enum.map(ids, &Book.latest({:valuation, &1}, :price, 2, d.(12)))
    Incremental.run_epoch(engine, %{epoch: 2, updates: updates})
  end
}

Benchee.run(jobs, warmup: 1, time: 2, memory_time: 0.5, print: [fast_warning: false])
