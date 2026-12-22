# Verifies the finance notebook scenario without Livebook/Kino.
#
#   mix run bench/verify_notebook.exs

unless Code.ensure_loaded?(ExSystolic.Examples.Finance.Book) do
  finance_lib = Path.expand("../examples/finance/lib", __DIR__)

  [
    "finance.ex",
    "finance/money.ex",
    "finance/position.ex",
    "finance/lifecycle.ex",
    "finance/valuation.ex",
    "finance/pnl.ex",
    "finance/pes.ex",
    "finance/book.ex"
  ]
  |> Enum.each(&Code.require_file(&1, finance_lib))
end

alias ExSystolic.Examples.Finance.{Book, Money}
alias ExSystolic.Incremental

d = &Money.d/1

instruments = [
  %{id: "AAPL", kind: :equity, multiplier: 1},
  %{id: "AAPL_C50", kind: :option, multiplier: 100, strike: 50}
]

{:ok, engine} = Book.new(instruments, trace: :full)

trade = fn id, seq, side, qty, price ->
  Book.event({:position, id}, :trades, seq, %{side: side, quantity: d.(qty), price: d.(price)})
end

price = fn id, rev, value ->
  Book.latest({:valuation, id}, :price, rev, d.(value))
end

expiry = fn id, seq, settlement ->
  Book.event({:lifecycle, id}, :expiry, seq, %{
    id: {:expiry, seq},
    strike: d.(50),
    settlement_price: d.(settlement)
  })
end

{:ok, engine, _} =
  Incremental.run_epoch(engine, %{
    epoch: 1,
    updates: [
      trade.("AAPL", 1, :buy, 100, 50),
      trade.("AAPL", 2, :sell, 40, 55),
      price.("AAPL", 1, 53),
      trade.("AAPL_C50", 1, :buy, 10, 2),
      expiry.("AAPL_C50", 1, 54)
    ]
  })

{:ok, portfolio} = Incremental.node_outputs(engine, :portfolio)
true = Decimal.equal?(portfolio.realized, d.(2200))
true = Decimal.equal?(portfolio.unrealized, d.(180))
true = Decimal.equal?(portfolio.total, d.(2380))

{:ok, engine, report} =
  Incremental.run_epoch(engine, %{epoch: 2, updates: [price.("AAPL", 2, 54)]})

{:ok, portfolio} = Incremental.node_outputs(engine, :portfolio)
true = Decimal.equal?(portfolio.total, d.(2440))
true = {:valuation, "AAPL"} in report.evaluated

{:ok, _engine, dup} =
  Incremental.run_epoch(engine, %{epoch: 3, updates: [expiry.("AAPL_C50", 1, 54)]})

true = dup.ignored != []
IO.puts("notebook scenario verified")
