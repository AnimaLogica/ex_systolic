# Phase 2: Review Guide

## What to check before approving

### Determinism parity

The most critical property: for any array configuration and input
streams, `Clock.run(array, ticks: n)` must produce the same result
whether `backend: :interpreted` or `backend: :partitioned`.

Verify with:

```elixir
alias ExSystolic.{Array, Clock, PE.MAC, Examples.GEMM}

a = [[1,2],[3,4]]
b = [[5,6],[7,8]]

interp = GEMM.run(a, b)

array =
  Array.new(rows: 2, cols: 2)
  |> Array.fill(MAC)
  |> Array.connect(:west_to_east)
  |> Array.connect(:north_to_south)
  |> Array.input(:west, GEMM.west_streams(a, 2, 2, 2))
  |> Array.input(:north, GEMM.north_streams(b, 2, 2, 2))

part = Clock.run(array, ticks: 5, backend: :partitioned)
        |> Array.result_matrix()

assert interp == part
```

### Boundary correctness

PEs across tile boundaries must communicate correctly.  The 4x4 GEMM
test with 2x2 tiles exercises this: PEs at tile edges must receive
data from neighbouring tiles.

### No cross-tile race conditions

The BSP barrier ensures no interleaving between compute and
communication.  Check that `Task.async_stream` completes all tile
computations before link writes begin.

### Interpreted backend still works

Run `mix test` -- all 111 original Phase 1 tests must still pass
unchanged.  No regressions.

### Performance

For arrays larger than ~8x8, the partitioned backend should show
wall-clock improvement on multi-core machines.  For small arrays, the
overhead of tile dispatch may make it slower than the interpreted
backend.  This is expected and acceptable.

## Risks and limitations

- **Tile size tuning**: too small = overhead dominates; too large = no parallelism
- **Memory duplication**: tile state is copied during dispatch
- **Single-node only**: no distributed execution yet
- **Poolex not yet wired**: Task.async_stream used for dispatch; Poolex
  pool is provisioned but idle
