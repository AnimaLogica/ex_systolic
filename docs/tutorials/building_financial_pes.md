# Building Financial PEs

This tutorial adds a risk limit to the book of positions in
`examples/finance`. The new node reports how much more of an instrument
can be held.

The code needs Decimal and the finance modules. Run it in
`iex -S mix` from `examples/finance`, after `mix deps.get`.

Each code block continues from the one before it. The result is shown
below the code.

## 1. Write the calculation as a pure function

Keep the calculation separate from the PE. You can then test it, and call
it, without an engine:

```elixir
alias ExSystolic.Examples.Finance.{Book, Money}
alias ExSystolic.Incremental
alias ExSystolic.Space.Graph

defmodule TutorialLimit do
  def headroom(:unpriced, _limit), do: :unpriced
  def headroom(market_value, limit), do: Decimal.sub(limit, market_value)
end

TutorialLimit.headroom(Decimal.new(4000), Decimal.new(5000))
```

```text
Decimal.new("1000")
```

An open position without a price has no market value, so the result is
`:unpriced`. Returning zero would be wrong without showing it.

## 2. Wrap it in a PE

The PE declares its ports and calls the function. The limit is an option,
because it belongs to the node and not to an update:

```elixir
defmodule TutorialLimitPE do
  @behaviour ExSystolic.IncrementalPE

  @impl true
  def init(opts), do: Money.d(Keyword.fetch!(opts, :limit))

  @impl true
  def ports do
    [
      %{name: :market_value, dir: :in, kind: :latest},
      %{name: :headroom, dir: :out, kind: :latest}
    ]
  end

  @impl true
  def update(limit, %{market_value: value}, _context) do
    {:ok, limit, %{headroom: TutorialLimit.headroom(value, limit)}}
  end

  @impl true
  def compare(:headroom, old, new), do: Money.eq?(old, new)
end

TutorialLimitPE.compare(:headroom, Decimal.new("1.0"), Decimal.new("1.00"))
```

```text
true
```

`compare/3` matters for money. `1.0` and `1.00` are the same amount but
different terms. Without it, the engine would treat the second as a
change.

## 3. Connect it

`Book.build/1` returns the graph and its PEs. Add the node to both:

```elixir
{graph, pes} = Book.build([%{id: "AAPL", kind: :equity}])

graph =
  graph
  |> Graph.add_node({:limit, "AAPL"})
  |> Graph.connect({{:valuation, "AAPL"}, :market_value}, {{:limit, "AAPL"}, :market_value})

pes = Map.put(pes, {:limit, "AAPL"}, {TutorialLimitPE, limit: 5000})
{:ok, engine} = Incremental.new(graph, pes)

engine.order
```

```text
[
  {:position, "AAPL"},
  {:valuation, "AAPL"},
  {:realized, "AAPL"},
  {:unrealized, "AAPL"},
  :portfolio,
  {:limit, "AAPL"}
]
```

## 4. Run it

Buy 100 shares before any price is known:

```elixir
buy =
  Book.event({:position, "AAPL"}, :trades, 1, %{
    side: :buy,
    quantity: Money.d(100),
    price: Money.d(38)
  })

{:ok, engine, _report} = Incremental.run_epoch(engine, %{epoch: 1, updates: [buy]})
Incremental.node_outputs(engine, {:limit, "AAPL"})
```

```text
{:ok, %{headroom: :unpriced}}
```

A price of 40 gives a market value of 4,000. Position and realized P&L do
not depend on the price, so they do not run:

```elixir
mark = Book.latest({:valuation, "AAPL"}, :price, 1, Money.d(40))
{:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 2, updates: [mark]})
{Incremental.node_outputs(engine, {:limit, "AAPL"}), report.evaluated}
```

```text
{{:ok, %{headroom: Decimal.new("1000")}},
 [{:valuation, "AAPL"}, {:unrealized, "AAPL"}, :portfolio, {:limit, "AAPL"}]}
```

## Design choices in the finance example

- **One owner for each fact.** Only Position holds quantity, cost basis,
  proceeds and cost released. A settlement reaches realized P&L through
  Position. A second path would count it twice.
- **Contract terms are options.** The strike is set when the book is built,
  so an expiry event cannot change it.
- **Trades are events, prices are latest values.** Two identical trades
  both count. Only the last price matters.
- **Missing is not zero.** With an unpriced position, the portfolio reports
  unrealized and total P&L as `:incomplete` and lists the instrument in
  `:unpriced`.
- **Order within an epoch.** Position applies trades, then settlements. A
  trade on a settled contract is an error.

## Limits

This is a teaching example, not an accounting framework. It covers long
positions at average cost, in one currency, without commissions or tax
lots. Expiry is settled in cash, without early exercise or delivery.
