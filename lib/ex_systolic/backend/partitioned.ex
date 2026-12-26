defmodule ExSystolic.Backend.Partitioned do
  @moduledoc """
  A tile-based parallel execution backend.

  The partitioned backend divides the array into rectangular tiles and
  dispatches tile computations in parallel.  Each tick follows the
  Bulk Synchronous Parallel (BSP) model:

  1. **Advance** -- reduce the remaining delay of every value in flight
  2. **Inject** -- push external input streams into boundary links
  3. **Read** -- read all link buffers (globally, before any PE executes)
  4. **Execute** -- run the PEs of each tile in parallel
  5. **Collect** -- gather all tile results
  6. **Write** -- write all outputs into link buffers
  7. **Record** -- merge trace events

  ## Dispatch strategies

  Two strategies are available, both deterministic:

  - **`:tasks`** (default) -- uses `Task.Supervisor.async_stream/4`
    against `ExSystolic.TaskSupervisor` with `ordered: true`.  Spawns
    one supervised task per tile per tick.
  - **`:pool`** -- uses the `:systolic_pool` Poolex pool of
    `ExSystolic.Backend.PoolexWorker` GenServers.  Reuses long-lived
    workers, eliminating per-tick task spawn overhead.  Select via
    `dispatch: :pool`.

  ## Determinism guarantee

  Even though tiles execute in parallel within a tick, the BSP barrier
  ensures that all tiles see the same frozen inputs for a given tick.
  No tile reads data produced by another tile in the same tick.  Trace
  events are sorted by `{tick, coord}` before recording so the trace
  list is byte-identical across runs and dispatch strategies.

  ## Options

  - `:ticks` -- number of ticks to run (required)
  - `:tile_rows` -- rows per tile (default: array rows, i.e. single tile)
  - `:tile_cols` -- cols per tile (default: array cols, i.e. single tile)
  - `:dispatch` -- `:tasks` (default) or `:pool`

  ## When to use

  Use this backend when each PE step does enough work to outweigh sending
  its tile to another process and back.  Measure first: for short steps such
  as `ExSystolic.PE.MAC`, the interpreted backend is faster at every size
  measured up to 16x16.  See `bench/gemm.exs`.

  ## Examples

      iex> alias ExSystolic.{Array, Backend.Partitioned, PE.MAC}
      iex> array = Array.new(rows: 2, cols: 2) |> Array.fill(MAC) |> Array.connect(:west_to_east) |> Array.connect(:north_to_south)
      iex> array = Array.input(array, :west, [{{0,0}, [1,2]}, {{1,0}, [3,4]}])
      iex> array = Array.input(array, :north, [{{0,0}, [5,7]}, {{0,1}, [6,8]}])
      iex> result = Partitioned.run(array, ticks: 5)
      iex> result.tick
      5

  """

  @behaviour ExSystolic.Backend

  alias ExSystolic.{Array, Space.Grid2D, TilePartitioner, Trace}
  alias ExSystolic.Backend.{Interpreted, LinkOps}

  @doc """
  Runs the array for the given number of ticks using tile-based parallel
  execution.

  Returns the final array state, which includes the updated PEs, links,
  tick counter, and trace.
  """
  @impl true
  @spec run(Array.t(), keyword()) :: Array.t()
  def run(array, opts) do
    ensure_grid2d!(array)
    ticks = Keyword.fetch!(opts, :ticks)
    dispatch = Keyword.get(opts, :dispatch, :tasks)
    tiles = tile_coords(array, opts)

    Enum.reduce(1..ticks//1, array, fn _, acc -> tick(acc, tiles, dispatch) end)
  end

  @doc """
  Executes a single tick using the partitioned backend.

  This is the BSP step: advance, inject, read, execute, collect, write,
  record.  Links are managed globally (like the interpreted backend);
  only PE execution is parallelized across tiles.

  ## Examples

      iex> alias ExSystolic.{Array, Backend.Partitioned, PE.MAC}
      iex> array = Array.new(rows: 2, cols: 1) |> Array.fill(MAC) |> Array.connect(:west_to_east)
      iex> array = Array.input(array, :west, [{{0,0}, [10]}, {{1,0}, [20]}])
      iex> array = Partitioned.step(array)
      iex> array.tick
      1

  """
  @spec step(Array.t(), keyword()) :: Array.t()
  def step(array, opts \\ []) do
    ensure_grid2d!(array)
    tick(array, tile_coords(array, opts), Keyword.get(opts, :dispatch, :tasks))
  end

  # The coordinates of each tile.  They do not change between ticks.
  defp tile_coords(array, opts) do
    array
    |> TilePartitioner.partition(Keyword.take(opts, [:tile_rows, :tile_cols]))
    |> Enum.map(& &1.coords)
  end

  defp tick(array, tiles, dispatch) do
    %{
      pes: pes,
      links: links,
      tick: tick,
      trace: trace,
      trace_enabled: trace_enabled,
      input_streams: input_streams
    } = array

    links_advanced = LinkOps.advance_links(links)

    {links_after_inject, remaining_streams} =
      LinkOps.inject_streams(links_advanced, input_streams)

    input_ports = Enum.map(links_after_inject, & &1.to)
    {inputs_map, drained_links} = LinkOps.drain_links(links_after_inject, input_ports)
    inputs = LinkOps.group_inputs(inputs_map)

    # Data sent to another process is copied, so each tile gets only its own.
    {new_pes, tick_outputs, events} =
      tiles
      |> Enum.map(&{Map.take(pes, &1), Map.take(inputs, &1)})
      |> dispatch_tiles(tick, trace_enabled, dispatch)
      |> merge_results()

    new_links = LinkOps.write_pe_outputs(drained_links, tick_outputs)

    new_trace =
      events
      |> Enum.sort_by(& &1.coord)
      |> Enum.reduce(trace, &Trace.record(&2, &1))

    %{
      array
      | pes: new_pes,
        links: new_links,
        tick: tick + 1,
        trace: new_trace,
        input_streams: remaining_streams
    }
  end

  defp dispatch_tiles(tiles, tick, trace_enabled, :tasks) do
    run_concurrently(tiles, fn {pes, inputs} ->
      Interpreted.execute_pes(pes, inputs, tick, trace_enabled)
    end)
  end

  defp dispatch_tiles(tiles, tick, trace_enabled, :pool) do
    run_concurrently(tiles, fn {pes, inputs} ->
      run_in_pool({:run_tile, pes, inputs, tick, trace_enabled})
    end)
  end

  defp dispatch_tiles(_tiles, _tick, _trace_enabled, other) do
    raise ArgumentError,
          "unknown dispatch strategy #{inspect(other)}; expected :tasks or :pool"
  end

  # Tasks run under the application's supervisor, so they cannot outlive
  # it.  Results are in the order of `tiles`.
  defp run_concurrently(tiles, fun) do
    ExSystolic.TaskSupervisor
    |> Task.Supervisor.async_stream(tiles, fun,
      max_concurrency: System.schedulers_online(),
      ordered: true,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, result} -> result end)
  end

  defp run_in_pool(request) do
    call_worker = &GenServer.call(&1, request, :infinity)

    case Poolex.run(:systolic_pool, call_worker, checkout_timeout: :infinity) do
      {:ok, result} ->
        result

      {:error, reason} ->
        raise "Poolex dispatch failed: #{inspect(reason)}"
    end
  after
    await_release()
  end

  # `Poolex.run/3` releases the worker with a cast.  If this process exits
  # before the pool handles it, Poolex treats the exit as a crash and kills
  # the worker, which may already be running another tile.  Messages from one
  # process arrive in order, so the reply shows that the release was handled.
  defp await_release, do: :sys.get_state(:systolic_pool)

  defp merge_results(tile_results) do
    Enum.reduce(tile_results, {%{}, %{}, []}, fn {pes, outputs, events},
                                                 {all_pes, all_outs, all} ->
      {Map.merge(all_pes, pes), Map.merge(all_outs, outputs), events ++ all}
    end)
  end

  defp ensure_grid2d!(%{space: {Grid2D, _opts}}), do: :ok

  defp ensure_grid2d!(%{space: {space_mod, _opts}}) do
    raise ArgumentError,
          "partitioned backend requires ExSystolic.Space.Grid2D, got #{inspect(space_mod)}"
  end
end
