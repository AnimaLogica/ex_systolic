defmodule ExSystolic.Backend.Interpreted do
  @moduledoc """
  The interpreted (single-BEAM-process) backend for systolic execution.

  This backend runs the entire array in one process, advancing tick by
  tick.  It is the simplest correct implementation and serves as the
  reference semantics for all future backends.

  ## Tick execution order (CRITICAL)

  Each tick executes in this **strict** order, matching the BSP
  contract documented in `ExSystolic.Backend`:

  1. **ADVANCE** -- decrement in-flight latency on every link.
  2. **INJECT** -- push pending external input streams into boundary
     link buffers (handled by `ExSystolic.Clock.step/1`).
  3. **READ**   -- read all ready link values (inputs from previous tick
     or from a completed delay).
  4. **EXECUTE** -- run every PE's `step/4` with those inputs
     (`execute_tick/4`).
  5. **COLLECT** -- gather all PE outputs.
  6. **WRITE**  -- write outputs into link buffers (for a later tick).
  7. **RECORD** -- optionally append trace events.

  This ordering guarantees that no PE reads data produced in the same
  tick.  All reads see values whose latency has elapsed; all writes
  prepare values for a future tick.

  Steps 1, 2, 3 and 6 are delegated to `ExSystolic.Backend.LinkOps`.

  ## Why not GenServer per PE?

  Per-PE GenServers introduce concurrency, non-deterministic scheduling,
  and coordination overhead.  The interpreted backend proves that
  correctness does not require concurrency.  Future backends may add
  parallelism, but the semantics must remain identical.
  """
  alias ExSystolic.Backend.LinkOps
  alias ExSystolic.Link
  alias ExSystolic.Trace

  @doc """
  Executes one tick for all PEs.

  Returns `{new_pes, tick_outputs, trace_events}` where:
  - `new_pes` -- updated PE map with new states
  - `tick_outputs` -- map of coord => outputs map
  - `trace_events` -- list of trace events (empty if tracing disabled)

  PEs are executed in sorted coordinate order, and trace events are
  returned in that order.

  ## Examples

      iex> pes = %{{0,0} => {ExSystolic.PE.MAC, 0}}
      iex> inputs_map = %{{{0,0}, :west} => 3, {{0,0}, :north} => 4}
      iex> {new_pes, outputs, _events} = ExSystolic.Backend.Interpreted.execute_tick(pes, inputs_map, 0, true)
      iex> new_pes[{0,0}] |> elem(1)
      12
      iex> outputs[{0,0}].result
      12

  """
  @spec execute_tick(
          %{ExSystolic.Space.coord() => {module(), ExSystolic.PE.state()}},
          %{{ExSystolic.Space.coord(), ExSystolic.Link.port_name()} => term()},
          non_neg_integer(),
          boolean()
        ) ::
          {%{ExSystolic.Space.coord() => {module(), ExSystolic.PE.state()}},
           %{ExSystolic.Space.coord() => ExSystolic.PE.outputs()}, [Trace.Event.t()]}
  def execute_tick(pes, inputs_map, tick, trace_enabled) do
    execute_pes(pes, LinkOps.group_inputs(inputs_map), tick, trace_enabled)
  end

  @doc """
  Executes one tick for the given PEs, with inputs already grouped by
  coordinate.

  Works like `execute_tick/4`.  `inputs` is the result of
  `ExSystolic.Backend.LinkOps.group_inputs/1`.  Use it to run part of an
  array without sending the inputs of every other PE.

  ## Examples

      iex> pes = %{{0, 0} => {ExSystolic.PE.MAC, 0}}
      iex> inputs = %{{0, 0} => %{west: 3, north: 4}}
      iex> {new_pes, _outputs, []} = ExSystolic.Backend.Interpreted.execute_pes(pes, inputs, 0, false)
      iex> new_pes
      %{{0, 0} => {ExSystolic.PE.MAC, 12}}

  """
  @spec execute_pes(
          %{ExSystolic.Space.coord() => {module(), ExSystolic.PE.state()}},
          %{ExSystolic.Space.coord() => ExSystolic.PE.inputs()},
          non_neg_integer(),
          boolean()
        ) ::
          {%{ExSystolic.Space.coord() => {module(), ExSystolic.PE.state()}},
           %{ExSystolic.Space.coord() => ExSystolic.PE.outputs()}, [Trace.Event.t()]}
  def execute_pes(pes, inputs, tick, trace_enabled) do
    pes
    |> Enum.sort_by(fn {coord, _} -> coord end)
    |> Enum.reduce({%{}, %{}, []}, fn {coord, {mod, state}}, {acc_pes, acc_outs, acc_evts} ->
      pe_inputs = Map.get(inputs, coord, %{})
      context = %{coord: coord}
      {new_state, pe_outputs} = mod.step(state, pe_inputs, tick, context)

      new_events =
        if trace_enabled do
          [
            %Trace.Event{
              tick: tick,
              coord: coord,
              inputs: pe_inputs,
              outputs: pe_outputs,
              state_before: state,
              state_after: new_state
            }
            | acc_evts
          ]
        else
          acc_evts
        end

      {Map.put(acc_pes, coord, {mod, new_state}), Map.put(acc_outs, coord, pe_outputs),
       new_events}
    end)
    |> then(fn {new_pes, outputs, events} ->
      {new_pes, outputs, Enum.reverse(events)}
    end)
  end

  @doc """
  Writes PE outputs into link buffers, returning updated links.

  Delegates to `ExSystolic.Backend.LinkOps.write_pe_outputs/2`.  The
  third argument (`input_streams`) is also injected for backwards
  compatibility; the returned tuple includes the remaining (deferred)
  streams.

  Prefer using the split helpers `ExSystolic.Backend.LinkOps.write_pe_outputs/2`
  and `ExSystolic.Backend.LinkOps.inject_streams/2` directly.

  ## Examples

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{0,1}, :west})
      iex> {new_links, _} = ExSystolic.Backend.Interpreted.write_outputs([link], %{{0,0} => %{east: 5}}, %{})
      iex> new_links |> hd() |> ExSystolic.Link.tick() |> ExSystolic.Link.peek()
      {:ok, 5}

  """
  @spec write_outputs(
          [Link.t()],
          %{ExSystolic.Space.coord() => ExSystolic.PE.outputs()},
          %{{ExSystolic.Space.coord(), ExSystolic.Link.port_name()} => [term()]}
        ) ::
          {[Link.t()], %{{ExSystolic.Space.coord(), ExSystolic.Link.port_name()} => [term()]}}
  def write_outputs(links, tick_outputs, input_streams) do
    updated_links = LinkOps.write_pe_outputs(links, tick_outputs)
    LinkOps.inject_streams(updated_links, input_streams)
  end

  @doc """
  Collects final results from the PEs.

  Returns a map of coord => state for all PEs.

  ## Examples

      iex> pes = %{{0,0} => {ExSystolic.PE.MAC, 42}}
      iex> ExSystolic.Backend.Interpreted.collect_results(pes)
      %{{0,0} => 42}

  """
  @spec collect_results(%{ExSystolic.Space.coord() => {module(), ExSystolic.PE.state()}}) ::
          %{ExSystolic.Space.coord() => term()}
  def collect_results(pes) do
    for {coord, {_mod, state}} <- pes, into: %{}, do: {coord, state}
  end
end
