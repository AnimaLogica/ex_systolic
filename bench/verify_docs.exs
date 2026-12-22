# Runs tutorial examples and notebook cells without Livebook/Kino.
#
#   mix run bench/verify_docs.exs
#   cd examples/finance && mix run ../../bench/verify_docs.exs

defmodule ExSystolic.Bench.VerifyDocs do
  def run do
    verify_graph_tutorial()
    verify_incremental_tutorial()
    verify_trace_tutorial()

    if Code.ensure_loaded?(Decimal) do
      verify_notebook_cells()
      verify_finance_tutorial()
    else
      IO.puts("skipping finance notebook and tutorial; Decimal is not loaded")
    end

    IO.puts("documentation examples verified")
  end

  defp verify_graph_tutorial do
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
    true = Array.result_map(result)[:dst] == 3
  end

  defp verify_incremental_tutorial do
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

    {:ok, engine} =
      Incremental.new(graph, %{src: TutorialDoublePE, dst: TutorialDoublePE}, trace: :full)

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{
        epoch: 1,
        updates: [%{type: :latest, node: :src, port: :in, revision: 1, value: 21}]
      })

    {:ok, outputs} = Incremental.node_outputs(engine, :dst)
    true = report.evaluated == [:src, :dst]
    true = outputs.out == 84
  end

  defp verify_trace_tutorial do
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

    {:ok, engine} =
      Incremental.new(graph, %{a: TutorialHoldPE, b: TutorialHoldPE}, trace: {:bounded, 100})

    {:ok, engine, report} =
      Incremental.run_epoch(engine, %{
        epoch: 1,
        updates: [%{type: :latest, node: :a, port: :in, revision: 1, value: 7}]
      })

    true = report.evaluated == [:a, :b]
    true = length(engine.trace.events) == 2
  end

  defp verify_finance_tutorial do
    alias ExSystolic.Examples.Finance.{Book, Money}
    alias ExSystolic.Incremental

    instruments = [%{id: "AAPL", kind: :equity, multiplier: 1}]
    {:ok, engine} = Book.new(instruments)

    {:ok, engine, _report} =
      Incremental.run_epoch(engine, %{
        epoch: 1,
        updates: [
          Book.event({:position, "AAPL"}, :trades, 1, %{
            side: :buy,
            quantity: Money.d(100),
            price: Money.d(50)
          })
        ]
      })

    {:ok, position} = Incremental.node_state(engine, {:position, "AAPL"})
    true = Decimal.equal?(position.quantity, Money.d(100))
  end

  defp verify_notebook_cells do
    unless Code.ensure_loaded?(ExSystolic.Examples.Finance.Book) do
      finance_lib = Path.expand("../examples/finance/lib", __DIR__)

      [
        "finance.ex",
        "finance/money.ex",
        "finance/position.ex",
        "finance/lifecycle.ex",
        "finance/valuation.ex",
        "finance/pnl.ex",
        "finance/pes.ex",
        "finance/book.ex"
      ]
      |> Enum.each(&Code.require_file(&1, finance_lib))
    end

    path = Path.expand("../notebooks/positions_and_pnl.livemd", __DIR__)

    code =
      path
      |> File.read!()
      |> notebook_cells()
      |> Enum.map(&prepare_cell/1)
      |> Enum.reject(&(&1 == :skip))
      |> Enum.join("\n")

    Code.eval_string(code, [], file: path)
    IO.puts("notebook cells verified")
  end

  defp notebook_cells(source) do
    source
    |> String.split(~r/^```elixir\n/m)
    |> Enum.drop(1)
    |> Enum.map(fn chunk ->
      chunk |> String.split("```", parts: 2) |> hd()
    end)
  end

  defp prepare_cell(cell) do
    cond do
      String.contains?(cell, "Mix.install") ->
        :skip

      String.contains?(cell, "Kino.Input.number") ->
        :skip

      String.contains?(cell, "Kino.Input.read") ->
        """
        chosen = 54
        {:ok, preview, preview_report} =
          Incremental.run_epoch(engine, %{epoch: 3, updates: [price.("AAPL", 3, chosen)]})

        {:ok, preview_port} = Incremental.node_outputs(preview, :portfolio)
        {preview_report.evaluated, preview_port}
        """

      true ->
        cell
    end
  end
end

ExSystolic.Bench.VerifyDocs.run()
