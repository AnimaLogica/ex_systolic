# Building a Graph

`ExSystolic.Space.Graph` is a directed acyclic graph of named nodes and
ports. This tutorial runs graphs tick by tick with ordinary
`ExSystolic.PE` modules. For evaluation on change, see
[Incremental Evaluation and Epochs](incremental_evaluation_and_epochs.md).

Use a graph when each node depends on particular others. A valuation
needs a holding and a price, not a neighbour to the north. For a regular
layout, such as a matrix, `ExSystolic.Space.Grid2D` is simpler.

Each code block continues from the one before it. The result is shown
below the code.

## A first graph

This PE adds up everything it receives and passes on what arrived in the
current tick:

```elixir
alias ExSystolic.{Array, Clock, PE, Trace}
alias ExSystolic.Space.Graph

defmodule TutorialSumPE do
  @behaviour ExSystolic.PE

  @impl true
  def init(_opts), do: 0

  @impl true
  def step(total, inputs, _tick, _context) do
    case for {_port, value} <- inputs, PE.present?(value), do: value do
      [] -> {total, %{}}
      values -> {total + Enum.sum(values), %{out: Enum.sum(values)}}
    end
  end
end

graph =
  Graph.new()
  |> Graph.add_node(:source)
  |> Graph.add_node(:sink)
  |> Graph.add_input(:source, :in)
  |> Graph.connect({:source, :out}, {:sink, :in})

array =
  Array.new(space: {Graph, graph})
  |> Array.fill(TutorialSumPE)
  |> Array.materialize_links()
  |> Array.input(:in, [{:source, [1, 2, 3]}])

array |> Clock.run(ticks: 4) |> Array.result_map()
```

```text
%{source: 6, sink: 6}
```

1. `Graph.add_input/3` declares a port that receives external data.
2. `Array.materialize_links/1` creates the links and validates the graph.
3. `Array.input/3` supplies one value per tick.

Three values need four ticks, because the sink reads each value one tick
after the source writes it. After three ticks the sink has only 1 and 2:

```elixir
array |> Clock.run(ticks: 3) |> Array.result_map()
```

```text
%{source: 6, sink: 3}
```

To give nodes different PEs or options, use `Array.put_pe/4` instead of
`Array.fill/2`.

## Fan-out and numbered ports

One output port can feed several nodes. An input port accepts only one
edge, so a node that combines several values needs one port for each. A
port name can be an atom or `{atom, term}`:

```elixir
fan_out =
  Graph.new()
  |> Graph.add_node(:source)
  |> Graph.add_node(:left)
  |> Graph.add_node(:right)
  |> Graph.add_node(:total)
  |> Graph.add_input(:source, :in)
  |> Graph.connect({:source, :out}, {:left, :in})
  |> Graph.connect({:source, :out}, {:right, :in})
  |> Graph.connect({:left, :out}, {:total, {:part, 1}})
  |> Graph.connect({:right, :out}, {:total, {:part, 2}})

run = fn graph, ticks ->
  Array.new(space: {Graph, graph})
  |> Array.fill(TutorialSumPE)
  |> Array.materialize_links()
  |> Array.input(:in, [{:source, [10]}])
  |> Array.trace(true)
  |> Clock.run(ticks: ticks)
end

fan_out |> run.(3) |> Array.result_map()
```

```text
%{source: 10, left: 10, right: 10, total: 20}
```

## Latency

An edge delivers its value one tick later by default. Set `:latency` to
delay it further. Here the right branch takes two ticks longer than the
left:

```elixir
delayed =
  Graph.new()
  |> Graph.add_node(:source)
  |> Graph.add_node(:total)
  |> Graph.add_input(:source, :in)
  |> Graph.connect({:source, :out}, {:total, {:part, 1}})
  |> Graph.connect({:source, :out}, {:total, {:part, 2}}, latency: 3)

for event <- Trace.for_coord(run.(delayed, 4).trace, :total) do
  {event.tick, event.state_after}
end
```

```text
[{0, 0}, {1, 10}, {2, 10}, {3, 20}]
```

The two values arrive in different ticks. If a PE must combine values
from the same moment, give both paths the same total latency.

## Errors

`Graph.add_node/2`, `Graph.add_input/3` and `Graph.connect/4` raise
`ArgumentError` for a repeated or unknown node, a port that is already
connected, and an invalid latency.

A cycle can only be found in the finished graph. `Graph.validate/1`
returns every problem it finds:

```elixir
fan_out
|> Graph.connect({:total, :out}, {:left, :feedback})
|> Graph.validate()
```

```text
{:error, [cycle: [:left, :total]]}
```

`Array.materialize_links/1` raises for an invalid graph. `Clock.run/2`
raises if a node has no PE.

## Limits

- Every cycle is rejected, even if its edges have latency.
- Partitioned execution supports only `Grid2D`.
- Incremental evaluation requires latency 1 on every edge.
