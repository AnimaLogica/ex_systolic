# Phase 2: Partitioned + Poolex Backend

## Overview

Phase 2 introduces a **partitioned execution backend** that parallelizes systolic array computation across multiple CPU cores using a tile-based approach.

### What changed

| Aspect | Phase 1 | Phase 2 |
|--------|---------|---------|
| Execution | Single-process, sequential | Tile-based, parallel via Task.async_stream |
| Backend | `Interpreted` only | `Interpreted` + `Partitioned` |
| Selection | Automatic | `Clock.run(array, ticks: n, backend: :partitioned)` |
| Determinism | By construction | By BSP barrier |
| Performance | Single-core | Multi-core (scales with schedulers) |

### Files added

- `lib/ex_systolic/application.ex` -- OTP application supervisor, starts Poolex pool
- `lib/ex_systolic/backend.ex` -- Backend behaviour (callback: `run/2`)
- `lib/ex_systolic/backend/partitioned.ex` -- Partitioned backend implementation
- `lib/ex_systolic/backend/poolex_worker.ex` -- GenServer worker for Poolex pool
- `lib/ex_systolic/tile.ex` -- Tile struct (grouping of PEs)
- `lib/ex_systolic/tile_partitioner.ex` -- Array-to-tiles partitioning logic
- `test/ex_systolic/tile_test.exs` -- Tile struct tests
- `test/ex_systolic/tile_partitioner_test.exs` -- Partitioner tests
- `test/ex_systolic/backend/partitioned_test.exs` -- Determinism parity, GEMM parity

### Files modified

- `lib/ex_systolic/clock.ex` -- Added `backend:` option to `run/2`
- `mix.exs` -- Added `poolex` dependency, Backend/Tiles doc groups

### What did NOT change

- PE semantics
- Link model
- Tick ordering (still bulk synchronous)
- Interpreted backend (all existing tests pass unchanged)
- Trace model
