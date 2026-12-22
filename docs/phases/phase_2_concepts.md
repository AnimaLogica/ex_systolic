# Phase 2: Concepts

## Bulk Synchronous Parallel (BSP)

The partitioned backend follows the **Bulk Synchronous Parallel** model:

1. **Compute phase** -- All tiles execute their PEs in parallel
2. **Barrier** -- No tile proceeds until all have finished
3. **Communication phase** -- Results are merged, links are updated

This is the same model used in high-performance computing, distributed
graph processing, and machine learning systems (e.g. TensorFlow's
between-graph replication).

### Why BSP?

Asynchronous execution introduces non-determinism: the order in which
PEs read and write links becomes scheduler-dependent.  BSP eliminates
this by ensuring that:

- All PEs read the same frozen link state for a given tick
- No PE reads data produced in the same tick
- Results are merged deterministically regardless of execution order

This matches the hardware reality: systolic arrays are clocked
circuits where all PEs advance simultaneously.

## Tiles

A **tile** is a rectangular group of PEs.  Tiles provide the mapping
from spatial structure to temporal execution:

- **Too fine** (1 PE per tile): excessive coordination overhead
- **Too coarse** (1 tile per array): no parallelism
- **Just right**: good data locality, parallel across tiles

This mirrors:
- GPU thread blocks
- TPU systolic partitions
- FPGA placement regions

## Design decision: centralized link management

The initial Phase 2 design tried to give each tile ownership of its
local links and track boundary I/O separately.  This proved fragile:
boundary links need careful coordination, and the bookkeeping was
complex and error-prone.

The working approach is simpler and more robust:

1. Links are managed **centrally** (same as the interpreted backend)
2. Only PE execution is parallelized across tiles
3. The global read-then-write ordering is preserved

This trades some potential locality optimization for correctness
simplicity.  Future phases can revisit tile-local link management
once the correctness contract is rock-solid.

## Why Poolex + Task.async_stream?

The prompt specified Poolex as the worker pool.  Poolex workers are
GenServer processes that persist across invocations, reducing allocation
overhead compared to `Task.async_stream`.

Currently the partitioned backend uses `Task.async_stream` for
dispatching tile work (which reuses the BEAM's scheduler threads
without persistent workers).  The Poolex pool and worker GenServer
are provisioned but not yet wired into the dispatch path.  This is an
explicit open design point -- the infrastructure is in place for when
benchmarking shows that persistent workers outperform task streams.

Rejected alternatives:
- **Task.async_stream only** -- no worker reuse, but simpler
- **NimblePool** -- optimized for resource pooling, not compute tasks
- **GenServer per PE** -- too many processes, high message overhead
