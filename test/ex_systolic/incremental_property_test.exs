defmodule ExSystolic.IncrementalPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ExSystolic.Incremental
  alias ExSystolic.Incremental.Trace
  alias ExSystolic.Space.Graph

  # Output `:out` is the seed, plus all events received so far, plus the
  # upstream `:out` values. Output `:echo` forwards the events of this epoch.
  defmodule NodePE do
    @moduledoc false
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: 0

    @impl true
    def ports(opts) do
      upstream = Enum.with_index(opts[:upstream])

      [
        %{name: :seed, dir: :in, kind: :latest, required: false},
        %{name: :events, dir: :in, kind: :events, required: false},
        %{name: :out, dir: :out, kind: :latest},
        %{name: :echo, dir: :out, kind: :events}
      ] ++
        Enum.map(upstream, fn {_, i} ->
          %{name: {:value, i}, dir: :in, kind: :latest, required: false}
        end) ++
        Enum.map(upstream, fn {_, i} ->
          %{name: {:echo, i}, dir: :in, kind: :events, required: false}
        end)
    end

    @impl true
    def update(total, inputs, _ctx) do
      received =
        inputs.events ++ for({{:echo, _}, events} <- inputs, event <- events, do: event)

      values = for {{:value, _}, value} <- inputs, do: value
      total = total + Enum.sum(received)
      out = total + Map.get(inputs, :seed, 0) + Enum.sum(values)
      {:ok, total, %{out: out, echo: received}}
    end
  end

  # Edges always run from a lower to a higher node number, so every generated
  # graph is acyclic. Fan-out, joins, diamonds and unconnected nodes all occur.
  defp dag do
    gen all(
          size <- integer(2..8),
          picks <- list_of(list_of(integer(0..100), max_length: 3), length: size)
        ) do
      picks
      |> Enum.with_index()
      |> Map.new(fn
        {_picks, 0} -> {0, []}
        {picks, node} -> {node, picks |> Enum.map(&rem(&1, node)) |> Enum.uniq()}
      end)
    end
  end

  # Small values make unchanged outputs, and so suppression, common.
  defp epochs do
    action = member_of([:seed, :event, :stale_seed, :duplicate_event])

    list_of(list_of({integer(0..100), action, integer(-2..2)}, max_length: 4),
      min_length: 2,
      max_length: 6
    )
  end

  defp new_engine(dag) do
    nodes = dag |> Map.keys() |> Enum.sort()

    graph =
      Enum.reduce(nodes, Graph.new(), fn node, graph ->
        graph
        |> Graph.add_node(node)
        |> Graph.add_input(node, :seed)
        |> Graph.add_input(node, :events)
      end)

    graph =
      for node <- nodes, {from, i} <- Enum.with_index(dag[node]), reduce: graph do
        graph ->
          graph
          |> Graph.connect({from, :out}, {node, {:value, i}})
          |> Graph.connect({from, :echo}, {node, {:echo, i}})
      end

    pes = Map.new(nodes, &{&1, {NodePE, upstream: dag[&1]}})
    {:ok, engine} = Incremental.new(graph, pes, trace: :full)
    engine
  end

  # An independent model. It recalculates every node from the full history and
  # uses no engine code.
  defp new_model(dag) do
    nodes = dag |> Map.keys() |> Enum.sort()

    %{
      dag: dag,
      nodes: nodes,
      seeds: %{},
      totals: Map.new(nodes, &{&1, 0}),
      revisions: %{},
      sequences: %{},
      outs: %{}
    }
  end

  defp model_epoch(model, actions) do
    {model, updates, accepted, ignored} =
      Enum.reduce(actions, {model, [], %{}, 0}, &model_action/2)

    start = %{received: %{}, outs: model.outs, affected: []}

    result =
      Enum.reduce(model.nodes, start, fn node, acc ->
        upstream = model.dag[node]
        own = Map.get(accepted, node, [])
        echoed = Enum.flat_map(upstream, &Map.get(acc.received, &1, []))
        received = for({:event, value} <- own, do: value) ++ echoed
        changed? = Enum.any?(upstream, &(acc.outs[&1] != model.outs[&1]))

        if own != [] or echoed != [] or changed? do
          %{
            received: Map.put(acc.received, node, received),
            outs: Map.put(acc.outs, node, model_out(model, node, acc, received)),
            affected: [node | acc.affected]
          }
        else
          acc
        end
      end)

    totals =
      Map.new(model.totals, fn {node, total} ->
        {node, total + Enum.sum(Map.get(result.received, node, []))}
      end)

    model = %{model | totals: totals, outs: result.outs}
    {model, Enum.reverse(updates), Enum.reverse(result.affected), ignored}
  end

  defp model_out(model, node, acc, received) do
    model.totals[node] + Enum.sum(received) + Map.get(model.seeds, node, 0) +
      Enum.sum(Enum.map(model.dag[node], &(acc.outs[&1] || 0)))
  end

  defp model_action({pick, action, value}, {model, updates, accepted, ignored}) do
    node = rem(pick, length(model.nodes))
    revision = Map.get(model.revisions, node, 0)
    seq = Map.get(model.sequences, node, 0)
    accept = &Map.update(accepted, node, [&1], fn list -> list ++ [&1] end)

    case action do
      :seed ->
        model = put_in(model.revisions[node], revision + 1)
        model = put_in(model.seeds[node], value)
        {model, [seed(node, revision + 1, value) | updates], accept.({:seed, value}), ignored}

      :event ->
        model = put_in(model.sequences[node], seq + 1)
        {model, [event(node, seq + 1, value) | updates], accept.({:event, value}), ignored}

      :stale_seed when revision > 0 ->
        {model, [seed(node, revision, value) | updates], accepted, ignored + 1}

      :duplicate_event when seq > 0 ->
        {model, [event(node, seq, value) | updates], accepted, ignored + 1}

      _nothing_to_repeat ->
        {model, updates, accepted, ignored}
    end
  end

  defp seed(node, revision, value),
    do: %{type: :latest, node: node, port: :seed, revision: revision, value: value}

  defp event(node, seq, value),
    do: %{type: :event, node: node, port: :events, seq: seq, value: value}

  defp run_all(engine, model, epochs, first_epoch) do
    epochs
    |> Enum.with_index(first_epoch)
    |> Enum.reduce({engine, model}, fn {actions, epoch}, {engine, model} ->
      {model, updates, affected, ignored} = model_epoch(model, actions)

      assert {:ok, engine, report} =
               Incremental.run_epoch(engine, %{epoch: epoch, updates: updates})

      # Node numbers are also the topological order, so this checks the exact
      # set, the order, and that no node runs twice.
      assert report.evaluated == affected
      assert report.skipped == length(model.nodes) - length(affected)
      assert length(report.ignored) == ignored
      assert_outputs(engine, model)
      {engine, model}
    end)
  end

  defp assert_outputs(engine, model) do
    for node <- model.nodes do
      {:ok, outputs} = Incremental.node_outputs(engine, node)
      assert outputs[:out] == model.outs[node]
    end
  end

  property "after every epoch, results equal a full recalculation on random DAGs" do
    check all(dag <- dag(), epochs <- epochs()) do
      run_all(new_engine(dag), new_model(dag), epochs, 1)
    end
  end

  property "replaying a corrected suffix from a checkpoint equals a clean corrected run" do
    check all(
            dag <- dag(),
            prefix <- epochs(),
            wrong <- epochs(),
            corrected <- epochs()
          ) do
      next = length(prefix) + 1
      {checkpoint, model} = run_all(new_engine(dag), new_model(dag), prefix, 1)
      _wrong_history = run_all(checkpoint, model, wrong, next)

      {replayed, _} = run_all(checkpoint, model, corrected, next)
      {clean, _} = run_all(new_engine(dag), new_model(dag), prefix ++ corrected, 1)

      assert Trace.logical_events(replayed.trace) == Trace.logical_events(clean.trace)
    end
  end

  test "a diamond evaluates its join once, after both branches" do
    engine = new_engine(%{0 => [], 1 => [0], 2 => [0], 3 => [1, 2]})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 1, updates: [seed(0, 1, 5)]})

    assert report.evaluated == [0, 1, 2, 3]
    assert {:ok, %{out: 10}} = Incremental.node_outputs(engine, 3)

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{epoch: 2, updates: [seed(0, 2, 7)]})

    assert report.evaluated == [0, 1, 2, 3]
    assert {:ok, %{out: 14}} = Incremental.node_outputs(engine, 3)
  end
end
