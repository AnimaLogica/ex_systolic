# Phase 1 Overview

## What was built

Phase 1 delivers a correct, minimal, interpreted systolic array simulator running in a single BEAM process. The implementation includes:

- **ExSystolic.Grid** -- rectangular coordinate geometry with neighbour lookups
- **ExSystolic.Link** -- FIFO communication channels between PE ports
- **ExSystolic.PE** -- behaviour for processing elements
- **ExSystolic.PE.MAC** -- multiply-accumulate PE (the classic systolic PE)
- **ExSystolic.Array** -- array construction: fill, connect, input
- **ExSystolic.Clock** -- tick-by-tick execution driver
- **ExSystolic.Trace** -- optional execution trace recording
- **ExSystolic.Backend.Interpreted** -- single-process reference backend
- **ExSystolic.Examples.GEMM** -- general matrix multiply using systolic wavefront

## Files added or changed

### New files

| File | Purpose |
|------|---------|
| `lib/ex_systolic/grid.ex` | Coordinate grid geometry |
| `lib/ex_systolic/link.ex` | FIFO link buffers |
| `lib/ex_systolic/pe.ex` | PE behaviour definition |
| `lib/ex_systolic/pe/mac.ex` | MAC PE implementation |
| `lib/ex_systolic/array.ex` | Array construction and configuration |
| `lib/ex_systolic/clock.ex` | Tick execution driver |
| `lib/ex_systolic/trace.ex` | Trace event recording and querying |
| `lib/ex_systolic/backend/interpreted.ex` | Interpreted backend |
| `lib/ex_systolic/examples/gemm.ex` | GEMM example |
| `test/ex_systolic/grid_test.exs` | Grid tests |
| `test/ex_systolic/link_test.exs` | Link tests |
| `test/ex_systolic/pe/mac_test.exs` | MAC PE tests |
| `test/ex_systolic/array_test.exs` | Array tests |
| `test/ex_systolic/clock_test.exs` | Clock tests |
| `test/ex_systolic/trace_test.exs` | Trace tests |
| `test/ex_systolic/backend/interpreted_test.exs` | Backend tests |
| `test/ex_systolic/examples/gemm_test.exs` | GEMM tests |
| `notebooks/introduction_to_systolic_arrays.livemd` | Tutorial livebook |

### Modified files

| File | Change |
|------|--------|
| `lib/ex_systolic.ex` | Replaced hello-world with version/0 and architecture docs |

## Design decisions

### Single-process interpreted backend

The entire array executes in one BEAM process. This is the simplest correct implementation and serves as the reference semantics for future backends. Per-PE GenServers were explicitly excluded because they introduce scheduling non-determinism and coordination overhead without improving correctness.

### Functional data structures

All data structures (Grid, Link, Array state) are plain immutable Elixir terms. No ETS, no Agents, no process dictionaries. This makes execution fully deterministic and testable.

### Boundary links for external input

External data enters the array through "virtual" boundary links whose `from` coordinates lie outside the grid (e.g. `{-1, r}` for west boundary, `{c, -1}` for north boundary). This unifies external input with internal PE-to-PE communication -- the Clock injects one value per tick from the input streams, and PEs read from links the same way regardless of source.

### Stream skewing for GEMM

The canonical systolic GEMM requires skewed input streams: row i of A is delayed by i ticks, column j of B is delayed by j ticks. This ensures that corresponding elements of A and B arrive at each PE simultaneously.

## Open design questions

1. **Link capacity > 1**: The current implementation supports capacity > 1 but the Clock only injects one value per tick. Should back-pressure be handled differently?
2. **Latency > 1**: The Link struct has a latency field but the interpreted backend treats all links as latency-1. Multi-latency links require a pipeline of buffers.
3. **PE output port routing**: Currently each output port maps to exactly one link. Future PEs may need fan-out (one output to multiple links).
4. **Trace memory**: Tracing stores all events in memory. For large arrays / many ticks, this becomes expensive. A streaming trace sink would be needed.

## What risks or limitations remain

- **Performance**: The interpreted backend is O(ticks * PEs) per tick with no parallelism. Large arrays will be slow.
- **Sparse data**: No support for sparse matrices or zero-skipping. Every PE executes every tick regardless of input.
- **No semi-ring abstraction**: The MAC PE hard-codes `*` and `+`. A future phase should extract the semi-ring into a configurable module.
