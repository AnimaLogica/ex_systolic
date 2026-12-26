defmodule ExSystolic.Backend do
  @moduledoc """
  Behaviour for systolic array execution backends.

  A backend implements the tick execution strategy.  All backends must
  produce **identical results** for the same inputs -- this is the
  determinism contract.

  ## Available backends

  | Backend | Module | Strategy |
  |---------|--------|----------|
  | Interpreted | `ExSystolic.Backend.Interpreted` | Single-process, sequential |
  | Partitioned | `ExSystolic.Backend.Partitioned` | Tile-based parallel via `Task.Supervisor` (default) or Poolex |

  ## Tick contract (BSP)

  Every backend must perform these seven steps in order, on every tick.
  Skipping or reordering them breaks determinism.

  1. **ADVANCE** -- reduce the remaining delay of every value in flight.
     Without this step, PE outputs never become readable.
  2. **INJECT** -- move the next value of each external input stream into
     its boundary link.  Defer it when the link is full.  Raise when no
     link matches the stream.
  3. **READ** -- take the ready value from every link, as a
     `{coord, port} => value` map.  A link with nothing ready yields
     `:empty`.
  4. **EXECUTE** -- call `PE.step/4` for every PE.  PEs may run in
     parallel only if they cannot see each other's outputs from the same
     tick.
  5. **COLLECT** -- gather the outputs as a `coord => outputs` map.
  6. **WRITE** -- write each output to every link that starts at its port.
     An output with no link, such as `:result`, is dropped.
  7. **RECORD** -- when tracing is enabled, record one `Trace.Event` for
     each PE, sorted by `{tick, coord}`.

  `ExSystolic.Backend.LinkOps` implements steps 1, 2, 3 and 6.  Use it
  instead of handling links directly.

  ## Selecting a backend

      # Default (interpreted)
      Clock.run(array, ticks: 10)

      # Explicit
      Clock.run(array, ticks: 10, backend: :interpreted)
      Clock.run(array, ticks: 10, backend: :partitioned, tile_rows: 4, tile_cols: 4)

      # Partitioned with Poolex pool
      Clock.run(array, ticks: 10, backend: :partitioned, dispatch: :pool)

  ## Implementing a custom backend

  A backend implements `c:run/2`.  This complete example runs one tick at
  a time in the calling process:

      defmodule SequentialBackend do
        @behaviour ExSystolic.Backend

        alias ExSystolic.Backend.{Interpreted, LinkOps}
        alias ExSystolic.Trace

        @impl true
        def run(array, opts) do
          ticks = Keyword.fetch!(opts, :ticks)
          Enum.reduce(1..ticks//1, array, fn _, acc -> tick(acc) end)
        end

        defp tick(array) do
          # 1. ADVANCE and 2. INJECT
          links = LinkOps.advance_links(array.links)
          {links, streams} = LinkOps.inject_streams(links, array.input_streams)

          # 3. READ
          {inputs, links} = LinkOps.drain_links(links, Enum.map(links, & &1.to))

          # 4. EXECUTE and 5. COLLECT
          {pes, outputs, events} =
            Interpreted.execute_tick(array.pes, inputs, array.tick, array.trace_enabled)

          # 6. WRITE
          links = LinkOps.write_pe_outputs(links, outputs)

          # 7. RECORD.  The events are already sorted.
          trace = Enum.reduce(events, array.trace, &Trace.record(&2, &1))

          %{
            array
            | pes: pes,
              links: links,
              input_streams: streams,
              tick: array.tick + 1,
              trace: trace
          }
        end
      end

  `Clock.run/2` accepts only the built-in backends.  Call a custom backend
  directly, for example `SequentialBackend.run(array, ticks: 10)`.  Its
  result must equal that of `Clock.run(array, ticks: 10)`, including the
  trace.
  """

  @doc """
  Executes the array for the given number of ticks.

  Must return the final `ExSystolic.Array.t()` with updated PE states,
  links, tick counter, and trace.  The result must be byte-equal across
  invocations with identical inputs (the determinism contract).
  """
  @callback run(ExSystolic.Array.t(), keyword()) :: ExSystolic.Array.t()
end
