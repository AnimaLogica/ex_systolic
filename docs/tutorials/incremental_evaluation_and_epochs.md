# Incremental Evaluation and Epochs

## What

`ExSystolic.Incremental` applies one input batch and commits a coherent
epoch. Nodes implement `ExSystolic.IncrementalPE`. Clocked PEs such
as MAC are rejected.

## Why

A price change should not replay every historical trade. Incremental
evaluation recomputes only nodes whose inputs changed, while keeping
local PE state.

## How

```elixir
alias ExSystolic.Incremental
alias ExSystolic.Space.Graph

defmodule TutorialDoublePE do
  @behaviour ExSystolic.IncrementalPE

  def init(_opts), do: 0

  def ports do
    [
      %{name: :in, dir: :in, kind: :latest, required: true},
      %{name: :out, dir: :out, kind: :latest}
    ]
  end

  def update(_state, %{in: value}, _ctx), do: {:ok, value * 2, %{out: value * 2}}
end

graph =
  Graph.new()
  |> Graph.add_node(:src)
  |> Graph.add_node(:dst)
  |> Graph.add_input(:src, :in)
  |> Graph.connect({:src, :out}, {:dst, :in})

{:ok, engine} = Incremental.new(graph, %{src: TutorialDoublePE, dst: TutorialDoublePE}, trace: :full)

{:ok, engine, report} =
  Incremental.run_epoch(engine, %{
    epoch: 1,
    updates: [%{type: :latest, node: :src, port: :in, revision: 1, value: 21}]
  })

{:ok, outputs} = Incremental.node_outputs(engine, :dst)
{report.evaluated, outputs}
```

`:latest` ports keep the last value. A later equal output is
suppressed. `:events` ports deliver every occurrence and are never
suppressed. Two identical sales must travel as events, or as a
cumulative `:latest` total.

Epoch numbers must increase. Each node runs at most once, in
topological order. A node missing a required value is reported as
waiting and keeps its events. A required `:events` input is ready only
while events are pending, so declare it with `required: false` if the
node must also react to its other inputs.

An `:events` output must be a list. Writing to an undeclared port, a
malformed batch, and any failure in a PE return
`{:error, %ExSystolic.Incremental.Error{}}`. The epoch is abandoned and
the previous engine stays usable.

Latest revisions at or below the last accepted revision are ignored.
Event sequence numbers start at 1 and must be contiguous. A gap
rejects the batch. Reusing a sequence number with a different payload
cannot be detected; that is a correction.

## Corrections

Replay the corrected sequence from a clean engine or from a checkpoint
(an earlier engine value). Do not subtract an earlier increment.

## Alternatives

Full recalculation is simpler and sometimes faster on tiny graphs.
A GenServer per node introduces arrival-order nondeterminism.

## Limits

Incremental graphs are interpreted only in v0.3.0. Edges must have
latency 1. Checkpoints are ordinary engine values; serialized
compatibility across versions is not promised.
