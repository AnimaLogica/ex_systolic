# Building Financial PEs

## What

The finance example in `examples/finance/` keeps pure accounting
functions behind thin `IncrementalPE` adapters. Position is the sole
owner of quantity, cost basis, proceeds, and cost released.

Run the example from that Mix project so Decimal is available:

```bash
cd examples/finance
mix test
```

## Why

If Lifecycle and Realized P&L both applied settlement, the same payout
could be counted twice. Settlement reaches realized P&L only through
Position.

## How

```elixir
alias ExSystolic.Examples.Finance.{Book, Money}
alias ExSystolic.Incremental

instruments = [%{id: "AAPL", kind: :equity, multiplier: 1}]
{:ok, engine} = Book.new(instruments)

{:ok, engine, _report} =
  Incremental.run_epoch(engine, %{
    epoch: 1,
    updates: [
      Book.event({:position, "AAPL"}, :trades, 1, %{
        side: :buy,
        quantity: Money.d(100),
        price: Money.d(50)
      })
    ]
  })

{:ok, position} = Incremental.node_state(engine, {:position, "AAPL"})
position.quantity
```

Within an epoch, Position applies trades first, then settlements.
A trade on a settled contract is an error. Average cost is long-only.
Overselling is an error.

Compare `Decimal` outputs with `Decimal.equal?/2`. `1.0` and `1.00`
are different terms and the same number.

An open position with no price is `:unpriced`. The portfolio then
reports unrealized and total P&L as `:incomplete`, never as zero.

## Alternatives

A single PE that owns the whole book is simpler and does not
demonstrate dependency evaluation. Tax lots, shorts, and commissions
are out of scope.

## Limits

This is a teaching example, not an accounting framework. Cash-settled
expiry is simplified: no physical delivery, early exercise, or
clearing postings.
