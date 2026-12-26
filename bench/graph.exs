# Incremental graph benchmarks, compared with a full recalculation.
#
#   mix run bench/graph.exs
#
# Each `full` job calls the same functions as the PEs, once per node in
# topological order, and starts from the same inputs.  Before measuring, the
# script checks that both ways give the same value for every node.

alias ExSystolic.{Array, Clock, Incremental}
alias ExSystolic.Space.Graph

defmodule ExSystolic.Bench.Functions do
  # Inputs are in edge order.
  def pass([value]), do: value
  def add(values), do: Enum.sum(values)
end

defmodule ExSystolic.Bench.Pass do
  @behaviour ExSystolic.IncrementalPE
  def init(_), do: nil

  def ports do
    [%{name: :in, dir: :in, kind: :latest}, %{name: :out, dir: :out, kind: :latest}]
  end

  def update(state, %{in: value}, _ctx) do
    {:ok, state, %{out: ExSystolic.Bench.Functions.pass([value])}}
  end
end

defmodule ExSystolic.Bench.Add do
  @behaviour ExSystolic.IncrementalPE
  def init(_), do: nil

  def ports do
    [
      %{name: :left, dir: :in, kind: :latest},
      %{name: :right, dir: :in, kind: :latest, required: false},
      %{name: :out, dir: :out, kind: :latest}
    ]
  end

  def update(state, inputs, _ctx) do
    {:ok, state, %{out: inputs |> Map.values() |> ExSystolic.Bench.Functions.add()}}
  end
end

defmodule ExSystolic.Bench.ClockedPass do
  @behaviour ExSystolic.PE
  def init(_), do: nil

  def step(state, inputs, _tick, _context) do
    value =
      inputs
      |> Map.values()
      |> Enum.find(state, &ExSystolic.PE.present?/1)

    outputs = if ExSystolic.PE.present?(value), do: %{out: value}, else: %{}
    {value, outputs}
  end
end

alias ExSystolic.Bench.{Add, ClockedPass, Functions, Pass}

chain = fn n ->
  graph = Enum.reduce(1..n, Graph.new(), &Graph.add_node(&2, &1))

  graph =
    Enum.reduce(2..n//1, graph, &Graph.connect(&2, {&1 - 1, :out}, {&1, :in}))

  {Graph.add_input(graph, 1, :in), Map.new(1..n, &{&1, Pass})}
end

fanout = fn n ->
  graph = Graph.new() |> Graph.add_node(1) |> Graph.add_input(1, :in)

  graph =
    Enum.reduce(2..n//1, graph, fn id, graph ->
      graph |> Graph.add_node(id) |> Graph.connect({1, :out}, {id, :in})
    end)

  {graph, Map.new(1..n, &{&1, Pass})}
end

# A binary tree that adds `n / 2` leaves.
aggregate = fn n ->
  leaves = Enum.map(1..div(n, 2), &{:leaf, &1})

  graph =
    Enum.reduce(leaves, Graph.new(), &(&2 |> Graph.add_node(&1) |> Graph.add_input(&1, :in)))

  add_level = fn add_level, graph, nodes, level ->
    if length(nodes) == 1 do
      graph
    else
      {parents, graph} =
        nodes
        |> Enum.chunk_every(2)
        |> Enum.with_index()
        |> Enum.map_reduce(graph, fn {children, i}, graph ->
          parent = {:sum, level, i}

          graph =
            children
            |> Enum.zip([:left, :right])
            |> Enum.reduce(Graph.add_node(graph, parent), fn {child, port}, graph ->
              Graph.connect(graph, {child, :out}, {parent, port})
            end)

          {parent, graph}
        end)

      add_level.(add_level, graph, parents, level + 1)
    end
  end

  graph = add_level.(add_level, graph, leaves, 1)
  {graph, Map.new(Graph.nodes(graph), &{&1, if(match?({:leaf, _}, &1), do: Pass, else: Add)})}
end

# Returns a function that calculates every node from the external inputs.
full = fn {graph, pes} ->
  sources = Enum.group_by(Graph.edges(graph), &elem(&1.to, 0), &elem(&1.from, 0))
  functions = %{Pass => &Functions.pass/1, Add => &Functions.add/1}

  steps =
    for id <- Graph.topological_order(graph) do
      {id, functions[pes[id]], Map.get(sources, id, [{:input, id}])}
    end

  fn inputs ->
    Enum.reduce(steps, inputs, fn {id, function, from}, values ->
      Map.put(values, id, function.(Enum.map(from, &Map.fetch!(values, &1))))
    end)
  end
end

batch = fn epoch, values ->
  updates =
    for {{:input, id}, value} <- values do
      %{type: :latest, node: id, port: :in, revision: epoch, value: value}
    end

  %{epoch: epoch, updates: updates}
end

# Changes `changed` inputs of an engine that already has a value everywhere.
compare = fn name, {graph, pes} = built, changed ->
  {:ok, engine} = Incremental.new(graph, pes)
  before = Map.new(Graph.inputs(graph), fn {id, :in} -> {{:input, id}, 1} end)
  {:ok, engine, _report} = Incremental.run_epoch(engine, batch.(1, before))

  changes = before |> Enum.sort() |> Enum.take(changed) |> Map.new(fn {key, _} -> {key, 2} end)
  inputs = Map.merge(before, changes)
  update = batch.(2, changes)
  recalculate = full.(built)

  {:ok, updated, report} = Incremental.run_epoch(engine, update)
  values = recalculate.(inputs)

  for id <- Graph.nodes(graph) do
    {:ok, %{out: value}} = Incremental.node_outputs(updated, id)
    if value != values[id], do: raise("#{name}: node #{inspect(id)} differs")
  end

  IO.puts("#{name}: #{length(report.evaluated)} of #{length(Graph.nodes(graph))} nodes evaluated")

  [
    {"#{name}_incremental", fn -> Incremental.run_epoch(engine, update) end},
    {"#{name}_full", fn -> recalculate.(inputs) end}
  ]
end

clocked = fn name, {graph, _pes}, n ->
  array =
    Array.new(space: {Graph, graph})
    |> Array.fill(ClockedPass)
    |> Array.materialize_links()
    |> Array.input(:in, [{1, [1]}])

  [{"#{name}_clocked", fn -> Clock.run(array, ticks: n) end}]
end

jobs =
  Enum.flat_map([100, 1_000, 10_000], fn n ->
    chain = chain.(n)
    tree = aggregate.(n)

    compare.("chain_#{n}", chain, 1) ++
      compare.("fanout_#{n}", fanout.(n), 1) ++
      compare.("aggregate_#{n}_all_leaves", tree, div(n, 2)) ++
      compare.("aggregate_#{n}_one_leaf", tree, 1) ++
      if(n <= 1_000, do: clocked.("chain_#{n}", chain, n), else: [])
  end)

Benchee.run(Map.new(jobs),
  warmup: 0.3,
  time: 1.5,
  memory_time: 0.3,
  print: [fast_warning: false]
)
