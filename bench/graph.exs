# Incremental graph propagation benchmarks.
#
#   mix run bench/graph.exs

Code.require_file("support.exs", __DIR__)

alias ExSystolic.{Array, Clock, Incremental}
alias ExSystolic.Space.Graph

defmodule ExSystolic.Bench.Pass do
  @behaviour ExSystolic.IncrementalPE
  def init(_), do: nil

  def ports do
    [
      %{name: :in, dir: :in, kind: :latest, required: false},
      %{name: :seed, dir: :in, kind: :latest, required: false},
      %{name: :out, dir: :out, kind: :latest}
    ]
  end

  def update(_state, inputs, _ctx) do
    value = Map.get(inputs, :in, Map.get(inputs, :seed, 0))
    {:ok, value, %{out: value}}
  end
end

defmodule ExSystolic.Bench.Add do
  @behaviour ExSystolic.IncrementalPE
  def init(_), do: 0

  def ports do
    [
      %{name: :left, dir: :in, kind: :latest, required: false},
      %{name: :right, dir: :in, kind: :latest, required: false},
      %{name: :out, dir: :out, kind: :latest}
    ]
  end

  def update(_state, inputs, _ctx) do
    value = Map.get(inputs, :left, 0) + Map.get(inputs, :right, 0)
    {:ok, value, %{out: value}}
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

chain = fn n ->
  nodes = Enum.map(0..(n - 1), &:"c#{&1}")

  graph =
    nodes
    |> Enum.reduce(Graph.new(), &Graph.add_node(&2, &1))
    |> Graph.add_input(:c0, :seed)

  graph =
    Enum.reduce(1..(n - 1)//1, graph, fn i, acc ->
      Graph.connect(acc, {:"c#{i - 1}", :out}, {:"c#{i}", :in})
    end)

  pes = Map.new(nodes, &{&1, ExSystolic.Bench.Pass})
  {:ok, engine} = Incremental.new(graph, pes)
  {engine, graph, nodes}
end

fanout = fn n ->
  leaves = Enum.map(1..(n - 1)//1, &:"f#{&1}")
  graph = Graph.new() |> Graph.add_node(:root) |> Graph.add_input(:root, :seed)

  graph =
    Enum.reduce(leaves, graph, fn id, acc ->
      acc
      |> Graph.add_node(id)
      |> Graph.connect({:root, :out}, {id, :in})
    end)

  pes = Map.new([:root | leaves], &{&1, ExSystolic.Bench.Pass})
  {:ok, engine} = Incremental.new(graph, pes)
  engine
end

aggregate = fn n ->
  leaf_count = div(n, 2)
  leaves = Enum.map(1..leaf_count//1, &:"leaf#{&1}")
  internals = Enum.map(1..(n - leaf_count)//1, &:"sum#{&1}")

  graph =
    Enum.reduce(leaves, Graph.new(), fn id, acc ->
      acc |> Graph.add_node(id) |> Graph.add_input(id, :seed)
    end)

  graph = Enum.reduce(internals, graph, &Graph.add_node(&2, &1))

  {graph, _next} =
    Enum.reduce(internals, {graph, leaves}, fn sum_id, {acc, pending} ->
      case pending do
        [left, right | rest] ->
          acc =
            acc
            |> Graph.connect({left, :out}, {sum_id, :left})
            |> Graph.connect({right, :out}, {sum_id, :right})

          {acc, rest ++ [sum_id]}

        [left] ->
          acc = Graph.connect(acc, {left, :out}, {sum_id, :left})
          {acc, [sum_id]}

        [] ->
          {acc, []}
      end
    end)

  pes =
    leaves
    |> Map.new(&{&1, ExSystolic.Bench.Pass})
    |> Map.merge(Map.new(internals, &{&1, ExSystolic.Bench.Add}))

  {:ok, engine} = Incremental.new(graph, pes)
  {engine, leaves}
end

clocked_chain = fn n ->
  {_engine, graph, nodes} = chain.(n)

  Array.new(space: {Graph, graph})
  |> Array.fill(ExSystolic.Bench.ClockedPass)
  |> Array.materialize_links()
  |> Array.input(:seed, [{:c0, [1]}])
  |> then(&{&1, n, nodes})
end

full_chain = fn n, value ->
  Enum.reduce(1..n//1, value, fn _, acc -> acc end)
end

jobs =
  [100, 1_000, 10_000]
  |> Enum.flat_map(fn n ->
    {chain_engine, _graph, _nodes} = chain.(n)
    fan_engine = fanout.(n)
    {agg_engine, agg_leaves} = aggregate.(n)

    incremental = [
      {"chain_#{n}_incremental",
       fn ->
         Incremental.run_epoch(chain_engine, %{
           epoch: 1,
           updates: [%{type: :latest, node: :c0, port: :seed, revision: 1, value: 1}]
         })
       end},
      {"chain_#{n}_full", fn -> full_chain.(n, 1) end},
      {"fanout_#{n}_incremental",
       fn ->
         Incremental.run_epoch(fan_engine, %{
           epoch: 1,
           updates: [%{type: :latest, node: :root, port: :seed, revision: 1, value: 1}]
         })
       end},
      {"aggregate_#{n}_incremental",
       fn ->
         updates =
           Enum.map(agg_leaves, fn id ->
             %{type: :latest, node: id, port: :seed, revision: 1, value: 1}
           end)

         Incremental.run_epoch(agg_engine, %{epoch: 1, updates: updates})
       end}
    ]

    if n <= 1_000 do
      {array, ticks, _nodes} = clocked_chain.(n)

      incremental ++
        [
          {"chain_#{n}_clocked", fn -> Clock.run(array, ticks: ticks) end}
        ]
    else
      incremental
    end
  end)
  |> Map.new()

Benchee.run(jobs, warmup: 1, time: 2, memory_time: 0.5, print: [fast_warning: false])
