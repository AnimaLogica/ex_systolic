# Portfolio updates, compared with a full recalculation.
# Run from examples/finance so Decimal and the finance modules are available:
#
#   cd examples/finance && mix run ../../bench/portfolio.exs
#
# Both ways return the same three totals: realized, unrealized and total P&L.
# The full calculation uses the finance functions directly, without the engine.
# It repeats every trade, so each job runs with a short and a long history.

alias ExSystolic.Examples.Finance.{Book, Money, PnL, Position, Valuation}
alias ExSystolic.Incremental

d = &Money.d/1
ids = for i <- 1..25, do: "I#{i}"

recalculate = fn trades, prices ->
  PnL.aggregate(
    for id <- ids do
      {:ok, position} = Position.apply_events(Position.new(), trades[id], [])
      value = Valuation.market_value(position, prices[id])

      {id, PnL.realized(position.proceeds, position.cost_released),
       PnL.unrealized(position.cost_basis, value)}
    end
  )
end

# Returns the starting engine, trades and prices for a history length.
build = fn count ->
  history = for i <- 1..count, do: %{side: :buy, quantity: d.(10), price: d.(10 + rem(i, 5))}
  prices = Map.new(ids, &{&1, d.(11)})
  {:ok, engine} = Book.new(Enum.map(ids, &%{id: &1, kind: :equity}))

  trades =
    for id <- ids, {trade, seq} <- Enum.with_index(history, 1) do
      Book.event({:position, id}, :trades, seq, trade)
    end

  marks = for id <- ids, do: Book.latest({:valuation, id}, :price, 1, prices[id])
  {:ok, engine, _report} = Incremental.run_epoch(engine, %{epoch: 1, updates: trades ++ marks})
  %{engine: engine, trades: Map.new(ids, &{&1, history}), prices: prices, count: count}
end

sale = %{side: :sell, quantity: d.(1), price: d.(12)}

changes = %{
  "one_price" => {Enum.take(ids, 1), []},
  "ten_prices" => {Enum.take(ids, 10), []},
  "all_prices" => {ids, []},
  "one_trade" => {[], Enum.take(ids, 1)}
}

jobs =
  Enum.flat_map(changes, fn {name, {priced, traded}} ->
    incremental = fn %{engine: engine, count: count} ->
      updates =
        Enum.map(priced, &Book.latest({:valuation, &1}, :price, 2, d.(12))) ++
          Enum.map(traded, &Book.event({:position, &1}, :trades, count + 1, sale))

      {:ok, engine, _report} = Incremental.run_epoch(engine, %{epoch: 2, updates: updates})
      {:ok, totals} = Incremental.node_outputs(engine, :portfolio)
      totals
    end

    # The changed inputs are prepared outside the measurement.
    prepare = fn input ->
      prices = Map.merge(input.prices, Map.new(priced, &{&1, d.(12)}))
      trades = Map.merge(input.trades, Map.new(traded, &{&1, input.trades[&1] ++ [sale]}))
      Map.merge(input, %{new_prices: prices, new_trades: trades})
    end

    full = fn input -> recalculate.(input.new_trades, input.new_prices) end

    [
      {"#{name}_incremental", {incremental, before_scenario: prepare}},
      {"#{name}_full", {full, before_scenario: prepare}}
    ]
  end)
  |> Map.new()

inputs = %{"1 trade each" => build.(1), "100 trades each" => build.(100)}

for {label, input} <- inputs, {name, _priced_and_traded} <- changes do
  [left, right] =
    for kind <- ["incremental", "full"] do
      {fun, before_scenario: prepare} = jobs["#{name}_#{kind}"]
      fun.(prepare.(input))
    end

  unless Enum.all?([:realized, :unrealized, :total], &Money.eq?(left[&1], right[&1])) do
    raise "#{name}, #{label}: the totals differ"
  end
end

Benchee.run(jobs,
  inputs: inputs,
  warmup: 0.5,
  time: 2,
  memory_time: 0.3,
  print: [fast_warning: false]
)
