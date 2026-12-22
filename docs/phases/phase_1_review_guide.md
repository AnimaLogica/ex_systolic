# Phase 1 Review Guide

## What the reviewer should check

### Is execution deterministic?

Yes. The interpreted backend uses purely functional data structures,
the clock enforces a strict read-before-write order, and no
concurrency is involved. Two runs with identical inputs produce
identical outputs. This is verified by the tick determinism test in
`test/ex_systolic/clock_test.exs`.

### Are ticks correctly isolated?

Yes. Each tick follows this order:
1. Inject external inputs into boundary links
2. Read all link buffers (consuming values from previous tick)
3. Execute all PE step functions
4. Write PE outputs into link buffers (for next tick)
5. Record trace events

Step 2 reads values that were written in step 4 of the *previous*
tick. No PE ever reads its own output from the same tick.

### Is data ever read and written in the same phase incorrectly?

No. The link buffer is read (drained) before PEs execute, and written
after PEs execute. With latency-1 links and capacity-1 buffers, there
is no opportunity for a read to see a same-tick write.

### Is link propagation correct under all conditions?

The Link module uses Erlang's `:queue` for FIFO ordering. Writes
fail with `{:error, :full}` when the buffer is at capacity. The
Clock reads before writing, so with capacity-1 the buffer is always
empty when a write occurs. Multi-capacity links have not been
stress-tested.

### Is GEMM actually systolic or just simulated?

It is genuinely systolic. The GEMM example:
1. Constructs a grid of MAC PEs
2. Connects them with west-to-east and north-to-south links
3. Feeds skewed input streams through boundary links
4. Runs the clock for k + m + n - 1 ticks

Data flows through the array exactly as in the Kung-Leiserson
systolic GEMM: A values propagate east, B values propagate south,
and partial sums accumulate in-place at each PE.

## Specific code to review

| File | What to check |
|------|---------------|
| `lib/ex_systolic/clock.ex:71-114` | Tick order: inject -> read -> execute -> write -> record |
| `lib/ex_systolic/backend/interpreted.ex:108-138` | PE execution: correct input routing, state transition |
| `lib/ex_systolic/pe/mac.ex:step/4` | MAC semantics: zero vs :empty vs absent inputs |
| `lib/ex_systolic/array.ex:connect/2` | Boundary link creation: west per row, north per column |
| `lib/ex_systolic/examples/gemm.ex:west_streams/4` | Stream skewing: leading zeros, trailing zeros, total length |

## Known limitations to flag

1. **Capacity > 1**: Links support capacity > 1 but the Clock always
   injects and reads exactly one value per tick. Back-pressure is
   untested.

2. **Latency > 1**: The Link struct has a latency field but the
   interpreted backend treats all links as latency-1. This field is
   reserved for future use.

3. **Trace memory**: All trace events are held in memory. No streaming
   or disk-based trace is implemented.

4. **No sparse support**: Every PE executes every tick, even when
   inputs are :empty. Zero-skipping would be needed for GraphBLAS
   compliance.

5. **PE output fan-out**: Each output port currently maps to exactly
   one link. Broadcasting an output to multiple links is not supported.

## Test coverage

Run `mix test --cover` to see the current coverage report. The target
is 70% minimum.

## Questions to ask before approving

1. Does the tick order guarantee that no PE reads same-tick data?
2. Are boundary links correctly positioned (west per row, north per column)?
3. Is the stream skewing formula correct for non-square matrices?
4. Does the MAC PE handle the :empty / absent / zero distinction correctly?
5. Is the `read_all_links` function safe when multiple input_ports map to
   different links that are modified in sequence?
