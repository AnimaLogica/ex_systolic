# Building a Graph

## What

`ExSystolic.Space.Graph` is a directed topology of named nodes and
ports. It implements `ExSystolic.Space`, so a graph can be filled,
linked, and run under `Clock.run/2` with ordinary `ExSystolic.PE`
modules.

## Why

A grid wires every PE to compass neighbours. Many calculations are
sparse: a valuation node needs a holding and a price, not a north
neighbour. A graph names those dependencies directly.

## How

```elixir
alias ExSystolic.{Array, Clock}
alias ExSystolic.Space.Graph

defmodule TutorialPassPE do
  @behaviour ExSystolic.PE

  def init(_opts), do: nil

  def step(state, inputs, _tick, _context) do
    value =
      inputs
      |> Map.values()
      |> Enum.find(state, &ExSystolic.PE.present?/1)

    outputs = if ExSystolic.PE.present?(value), do: %{out: value}, else: %{}
    {value, outputs}
  end
end

graph =
  Graph.new()
  |> Graph.add_node(:src)
  |> Graph.add_node(:dst)
  |> Graph.add_input(:src, :in)
  |> Graph.connect({:src, :out}, {:dst, :in})
  |> Graph.validate!()

array =
  Array.new(space: {Graph, graph})
  |> Array.put_pe(:src, TutorialPassPE)
  |> Array.put_pe(:dst, TutorialPassPE)
  |> Array.materialize_links()
  |> Array.input(:in, [{:src, [1, 2, 3]}])

result = Clock.run(array, ticks: 4)
Array.result_map(result)
```

Nodes and edges are enumerated in insertion order. Each destination
port accepts one edge. Fan-out is several edges from one source port.
Latency greater than 1 is allowed in clocked mode.

`Graph.validate/1` returns structured errors for unknown nodes,
duplicate destinations, invalid latency, and cycles. Missing PEs are
reported by `Graph.validate_pes/2` and by `Incremental.new/3`.

## Alternatives

- Keep using `Grid2D` when the algorithm is a regular stencil.
- Encode the graph as a custom `Space` without `Space.Graph`. You then
  own validation, topological order, and link materialization.

## Limits

v0.3.0 rejects every cycle. Incremental evaluation accepts only
latency-1 edges. Partitioned execution remains Grid2D-only.
