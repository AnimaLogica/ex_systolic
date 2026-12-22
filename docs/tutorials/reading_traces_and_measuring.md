# Reading Traces and Measuring Your Graph

## What

An epoch report lists evaluated nodes, waiting nodes, suppressed
outputs, ignored duplicates, and skipped count. Incremental traces
record `{epoch, step}` events. Telemetry emits one event per epoch.

## Why

Correctness is not enough. You need to see whether a price update
skipped the position node, and whether incremental evaluation is
actually cheaper than full recalculation.

## How

```elixir
alias ExSystolic.Incremental
alias ExSystolic.Space.Graph

defmodule TutorialHoldPE do
  @behaviour ExSystolic.IncrementalPE

  def init(_opts), do: nil

  def ports do
    [
      %{name: :in, dir: :in, kind: :latest, required: true},
      %{name: :out, dir: :out, kind: :latest}
    ]
  end

  def update(_state, %{in: value}, _ctx), do: {:ok, value, %{out: value}}
end

graph =
  Graph.new()
  |> Graph.add_node(:a)
  |> Graph.add_node(:b)
  |> Graph.add_input(:a, :in)
  |> Graph.connect({:a, :out}, {:b, :in})

{:ok, engine} = Incremental.new(graph, %{a: TutorialHoldPE, b: TutorialHoldPE}, trace: {:bounded, 100})

{:ok, engine, report} =
  Incremental.run_epoch(engine, %{
    epoch: 1,
    updates: [%{type: :latest, node: :a, port: :in, revision: 1, value: 7}]
  })

%{
  evaluated: report.evaluated,
  skipped: report.skipped,
  events: Enum.map(engine.trace.events, &{&1.epoch, &1.step, &1.node})
}
```

Trace modes:

- `:disabled` -- default, no events stored
- `:full` -- every evaluation
- `{:bounded, n}` -- last `n` events only

Durations are observational and excluded from
`ExSystolic.Incremental.Trace.logical_events/1`.

Telemetry:

```elixir
:telemetry.attach(
  "epochs",
  [:ex_systolic, :incremental, :epoch],
  fn _event, measurements, metadata, _config ->
    IO.inspect({measurements, metadata})
  end,
  nil
)
```

Benchmark against a plain full recalculation of the same pure
functions. Record evaluations, skips, time, memory, and the host.
See `bench/graph.exs` and `bench/portfolio.exs`.

## Alternatives

Wall-clock traces from a parallel workflow hide ordering. This engine
canonicalizes logical order and treats time as observational.

## Limits

Incremental evaluation can be slower than full recalculation when
almost every node is dirty, when the graph is tiny, or when report and
trace overhead dominate. Measure; do not assume a speedup.
