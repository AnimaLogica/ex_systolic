# Reading Traces and Measuring Your Graph

Three tools show what an incremental engine did:

| Tool | Answers |
| --- | --- |
| Report | Which nodes ran, waited, or were skipped in this epoch? |
| Trace | Why did a node run, and what changed? |
| Telemetry | How long do epochs take in a running system? |

Each code block continues from the one before it. The result is shown
below the code.

## A graph to observe

The first node rounds a value to tens. The second doubles the result:

```elixir
alias ExSystolic.Incremental
alias ExSystolic.Incremental.Trace
alias ExSystolic.Space.Graph

defmodule TutorialApplyPE do
  @behaviour ExSystolic.IncrementalPE

  @impl true
  def init(opts), do: Keyword.fetch!(opts, :fun)

  @impl true
  def ports do
    [%{name: :in, dir: :in, kind: :latest}, %{name: :out, dir: :out, kind: :latest}]
  end

  @impl true
  def update(fun, %{in: value}, _context), do: {:ok, fun, %{out: fun.(value)}}
end

graph =
  Graph.new()
  |> Graph.add_node(:round)
  |> Graph.add_node(:double)
  |> Graph.add_input(:round, :in)
  |> Graph.connect({:round, :out}, {:double, :in})

round_to_tens = &(round(&1 / 10) * 10)
double = &(&1 * 2)

pes = %{
  round: {TutorialApplyPE, fun: round_to_tens},
  double: {TutorialApplyPE, fun: double}
}

{:ok, engine} = Incremental.new(graph, pes, trace: {:bounded, 100})

update = fn number, value ->
  %{
    epoch: number,
    updates: [%{type: :latest, node: :round, port: :in, revision: number, value: value}]
  }
end

{:ok, engine, _report} = Incremental.run_epoch(engine, update.(1, 42))
{:ok, engine, report} = Incremental.run_epoch(engine, update.(2, 43))

Map.take(report, [:evaluated, :suppressed, :waiting, :skipped])
```

```text
%{evaluated: [:round], suppressed: [round: :out], waiting: [], skipped: 1}
```

43 also rounds to 40, so `:double` was skipped. Every node is counted once,
as evaluated, waiting, or skipped.

## Reading a trace

Choose the trace mode when you build the engine:

- `:disabled` stores nothing. This is the default.
- `{:bounded, n}` keeps the last `n` evaluations.
- `:full` keeps every evaluation, so memory grows with each epoch.

Each event is one evaluation of one node:

```elixir
for event <- Trace.events(engine.trace) do
  {event.epoch, event.node, event.provenance, event.changed, event.suppressed}
end
```

```text
[
  {1, :round, [in: 1], [:out], []},
  {1, :double, [in: 1], [:out], []},
  {2, :round, [in: 2], [], [:out]}
]
```

Read the last line as follows: in epoch 2, `:round` ran because version 2
of `:in` arrived, and its output did not change.

To find why a node ran, read `:provenance` and follow each port to the node
that feeds it. An internal input has the output version of that node. Both
nodes ran in epoch 1, and `:double` read version 1 of `:out`.

`:duration_us` differs on every run. Use `Trace.logical_events/1` to
compare two traces without it:

```elixir
replay = fn ->
  {:ok, engine} = Incremental.new(graph, pes, trace: :full)
  {:ok, engine, _report} = Incremental.run_epoch(engine, update.(1, 42))
  {:ok, engine, _report} = Incremental.run_epoch(engine, update.(2, 43))
  Trace.logical_events(engine.trace)
end

replay.() == Trace.logical_events(engine.trace)
```

```text
true
```

## Telemetry

Each committed epoch emits one event. Its duration is in native time
units, which differ between systems, so convert it:

```elixir
defmodule TutorialEpochLog do
  def handle(_event, measurements, metadata, pid) do
    microseconds = System.convert_time_unit(measurements.duration, :native, :microsecond)
    send(pid, {:epoch, metadata.epoch, measurements.evaluated, microseconds})
  end
end

:telemetry.attach(
  "tutorial-epochs",
  [:ex_systolic, :incremental, :epoch],
  &TutorialEpochLog.handle/4,
  self()
)

{:ok, _engine, _report} = Incremental.run_epoch(engine, update.(3, 50))
:telemetry.detach("tutorial-epochs")

receive do
  {:epoch, epoch, evaluated, microseconds} when microseconds >= 0 -> {epoch, evaluated}
end
```

```text
{3, 2}
```

## Measuring

An incremental engine must earn its overhead. Compare it with a plain
calculation that:

- calls the same functions
- produces the same results
- starts from the same inputs

Check that the results agree before you compare the times:

```elixir
full = fn value -> value |> round_to_tens.() |> double.() end

{:ok, updated, _report} = Incremental.run_epoch(engine, update.(3, 50))
{:ok, %{out: incremental}} = Incremental.node_outputs(updated, :double)

{incremental, full.(50)}
```

```text
{100, 100}
```

Then measure the median of many runs. A single run mostly shows noise:

```elixir
median_ns = fn fun ->
  times =
    for _ <- 1..1_001 do
      {time, _result} = :timer.tc(fun, :nanosecond)
      time
    end

  times |> Enum.sort() |> Enum.at(500)
end

%{
  incremental_ns: median_ns.(fn -> Incremental.run_epoch(engine, update.(3, 50)) end),
  full_ns: median_ns.(fn -> full.(50) end)
}
```

Here the plain calculation wins easily, because the functions do almost no
work. Incremental evaluation helps when a change affects few nodes, or when
the state it keeps is expensive to rebuild. It is slower when most nodes
change or the graph is very small.

The repository has complete benchmarks, with memory figures and results:

- `bench/graph.exs` compares graph shapes and sizes.
- `bench/portfolio.exs` compares price and trade updates in a finance book.
