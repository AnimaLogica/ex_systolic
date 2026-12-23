# Incremental Evaluation and Epochs

`ExSystolic.Incremental` evaluates only the nodes affected by a change.
You send it a batch of updates, and it returns the new engine and a
report. One batch and its result are an *epoch*.

Use it when a small change should not repeat a large calculation. If most
nodes change every time, a plain recalculation is simpler and can be
faster.

Each code block continues from the one before it. The result is shown
below the code.

## Ports

An incremental PE declares its ports. There are two kinds:

| Kind | Meaning | Example |
| --- | --- | --- |
| `:latest` | A current value. A new one replaces it | A price |
| `:events` | Occurrences. Every one counts | A sale |

This PE multiplies each quantity sold by the current price and keeps the
total. The second PE reports whether a target has been reached:

```elixir
alias ExSystolic.Incremental
alias ExSystolic.Space.Graph

defmodule TutorialRevenuePE do
  @behaviour ExSystolic.IncrementalPE

  @impl true
  def init(_opts), do: 0

  @impl true
  def ports do
    [
      %{name: :price, dir: :in, kind: :latest},
      %{name: :sold, dir: :in, kind: :events},
      %{name: :revenue, dir: :out, kind: :latest}
    ]
  end

  @impl true
  def update(revenue, %{price: price, sold: quantities}, _context) do
    revenue = revenue + price * Enum.sum(quantities)
    {:ok, revenue, %{revenue: revenue}}
  end
end

defmodule TutorialTargetPE do
  @behaviour ExSystolic.IncrementalPE

  @impl true
  def init(opts), do: Keyword.fetch!(opts, :target)

  @impl true
  def ports do
    [
      %{name: :revenue, dir: :in, kind: :latest},
      %{name: :reached?, dir: :out, kind: :latest}
    ]
  end

  @impl true
  def update(target, %{revenue: revenue}, _context) do
    {:ok, target, %{reached?: revenue >= target}}
  end
end

graph =
  Graph.new()
  |> Graph.add_node(:shop)
  |> Graph.add_node(:target)
  |> Graph.add_input(:shop, :price)
  |> Graph.add_input(:shop, :sold)
  |> Graph.connect({:shop, :revenue}, {:target, :revenue})

{:ok, engine} =
  Incremental.new(graph, %{shop: TutorialRevenuePE, target: {TutorialTargetPE, target: 100}})

price = &%{type: :latest, node: :shop, port: :price, revision: &1, value: &2}
sold = &%{type: :event, node: :shop, port: :sold, seq: &1, value: &2}

engine.order
```

```text
[:shop, :target]
```

The options in `{TutorialTargetPE, target: 100}` go to `init/1`.

## Waiting

A `:latest` input is required by default. A sale arrives before any price,
so the shop waits and keeps the sale:

```elixir
{:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 1, updates: [sold.(1, 3)]})
{report.evaluated, report.waiting}
```

```text
{[], [:shop]}
```

When the price arrives, the sale is counted:

```elixir
{:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 2, updates: [price.(1, 10)]})
{report.evaluated, Incremental.node_outputs(engine, :shop)}
```

```text
{[:shop, :target], {:ok, %{revenue: 30}}}
```

An `:events` input is optional by default. Declare it with
`required: true` only if the node should ignore its other inputs until an
event arrives. Use `required: false` for a `:latest` input the PE can do
without; its key is then missing until a value arrives.

## Events and suppression

Two identical sales are two events, so both count:

```elixir
checkpoint = engine

{:ok, engine, _report} =
  Incremental.run_epoch(engine, %{epoch: 3, updates: [sold.(2, 5), sold.(3, 5)]})

{Incremental.node_outputs(engine, :shop), Incremental.node_outputs(engine, :target)}
```

```text
{{:ok, %{revenue: 130}}, {:ok, %{reached?: true}}}
```

A new price does not change past revenue. The output is *suppressed*, and
the target node does not run:

```elixir
{:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 4, updates: [price.(2, 12)]})
{report.evaluated, report.suppressed, report.skipped}
```

```text
{[:shop], [shop: :revenue], 1}
```

Values are compared with `===`. Define `compare/3` in the PE when equal
values can differ in form, such as the decimals `1.0` and `1.00`.

## Duplicates and gaps

Each external input has its own numbering:

| Update | Number | At or below the last | Above the next |
| --- | --- | --- | --- |
| `:latest` | `:revision` | Ignored as stale | Accepted |
| `:event` | `:seq`, from 1 | Ignored as a duplicate | Batch rejected |

Sale 3 was already counted, so sending it again has no effect:

```elixir
{:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 5, updates: [sold.(3, 5)]})
report.ignored
```

```text
[%{reason: :duplicate, node: :shop, port: :sold, seq: 3}]
```

Sale 5 cannot be accepted before sale 4:

```elixir
{:error, error} = Incremental.run_epoch(engine, %{epoch: 6, updates: [sold.(5, 1)]})
{error.reason, error.node, error.details}
```

```text
{:event_gap, :shop, {:sold, 3, 5}}
```

After an error, continue with the engine you already have. Epoch 6 was not
used:

```elixir
{:ok, engine, _report} =
  Incremental.run_epoch(engine, %{epoch: 6, updates: [sold.(4, 1), sold.(5, 1)]})

Incremental.node_outputs(engine, :shop)
```

```text
{:ok, %{revenue: 154}}
```

A failure in a PE is reported in the same way.
`ExSystolic.Incremental.Error` lists every reason.

## Corrections

An engine is an ordinary value, so keeping an old one gives you a
checkpoint. To correct an event, replay from a checkpoint before it. Sale 2
was 4 items, not 5:

```elixir
{:ok, corrected, _report} =
  Incremental.run_epoch(checkpoint, %{epoch: 3, updates: [sold.(2, 4), sold.(3, 5)]})

{:ok, corrected, _report} =
  Incremental.run_epoch(corrected, %{
    epoch: 4,
    updates: [price.(2, 12), sold.(4, 1), sold.(5, 1)]
  })

Incremental.node_outputs(corrected, :shop)
```

```text
{:ok, %{revenue: 144}}
```

Do not send a corrected event with its old number to the current engine.
It is ignored as a duplicate, even if the value differs.

## Limits

- Every edge must have latency 1.
- Epochs run in one process.
- The structure of an engine can change between versions, so do not store
  one permanently. Store the updates and replay them.
