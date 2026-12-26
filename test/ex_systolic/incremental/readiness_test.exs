defmodule ExSystolic.Incremental.ReadinessTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Incremental
  alias ExSystolic.Space.Graph

  defmodule MarkPE do
    @moduledoc false
    # Counts trades and publishes `{price, trades so far}`.
    @behaviour ExSystolic.IncrementalPE

    @impl true
    def init(_opts), do: 0

    @impl true
    def ports(opts) do
      [
        %{name: :price, dir: :in, kind: :latest},
        Map.merge(%{name: :trades, dir: :in, kind: :events}, Map.new(opts)),
        %{name: :mark, dir: :out, kind: :latest}
      ]
    end

    @impl true
    def update(count, %{price: price, trades: trades}, _context) do
      count = count + length(trades)
      {:ok, count, %{mark: {price, count}}}
    end
  end

  defp engine(opts) do
    graph =
      Enum.reduce([:a, :b, :c], Graph.new(), fn id, graph ->
        graph
        |> Graph.add_node(id)
        |> Graph.add_input(id, :price)
        |> Graph.add_input(id, :trades)
      end)

    {:ok, engine} = Incremental.new(graph, Map.new([:a, :b, :c], &{&1, {MarkPE, opts}}))
    engine
  end

  defp price(node, revision, value),
    do: %{type: :latest, node: node, port: :price, revision: revision, value: value}

  defp trade(node, seq),
    do: %{type: :event, node: node, port: :trades, seq: seq, value: :sold}

  defp run(engine, epoch, updates),
    do: Incremental.run_epoch(engine, %{epoch: epoch, updates: updates})

  test "a price change is not held back by an :events input" do
    {:ok, engine, report} = run(engine([]), 1, [price(:a, 1, 10)])

    assert report.evaluated == [:a]
    assert Incremental.node_outputs(engine, :a) == {:ok, %{mark: {10, 0}}}

    {:ok, engine, _report} = run(engine, 2, [trade(:a, 1), trade(:a, 2)])
    assert Incremental.node_outputs(engine, :a) == {:ok, %{mark: {10, 2}}}
  end

  test "an :events input can be required" do
    {:ok, engine, report} = run(engine(required: true), 1, [price(:a, 1, 10)])
    assert {report.evaluated, report.waiting} == {[], [:a]}

    {:ok, engine, report} = run(engine, 2, [trade(:a, 1)])
    assert {report.evaluated, report.waiting} == {[:a], []}
    assert Incremental.node_outputs(engine, :a) == {:ok, %{mark: {10, 1}}}
  end

  test "every node is counted once: evaluated, waiting, or skipped" do
    {:ok, engine, report} = run(engine([]), 1, [price(:a, 1, 10), trade(:b, 1)])
    assert {report.evaluated, report.waiting, report.skipped} == {[:a], [:b], 1}

    # `:b` still waits, but this epoch does not affect it.
    {:ok, _engine, report} = run(engine, 2, [price(:a, 2, 11)])
    assert {report.evaluated, report.waiting, report.skipped} == {[:a], [], 2}
  end
end
