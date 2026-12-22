# Phase 2 Release Notes

## ExSystolic v0.2.0 -- Partitioned Backend

### New features

- **Partitioned execution backend**: tile-based parallel execution
  using `Task.async_stream`.  Select with
  `Clock.run(array, ticks: n, backend: :partitioned, tile_rows: 4, tile_cols: 4)`.

- **Backend behaviour**: `ExSystolic.Backend` callback `run/2` enables
  pluggable execution strategies.

- **Tile struct**: `ExSystolic.Tile` groups PEs for parallel dispatch.

- **Tile partitioner**: `ExSystolic.TilePartitioner.partition/2` divides
  arrays into configurable rectangular tiles.

- **Poolex worker pool**: `ExSystolic.Backend.PoolexWorker` GenServer
  workers provisioned via `ExSystolic.Application` supervisor.

### Backward compatibility

All Phase 1 APIs work unchanged.  The default backend remains
`:interpreted`.  No existing tests were modified.

### Determinism

Both backends produce identical results for the same inputs.  The
partitioned backend uses BSP barriers to prevent interleaving between
compute and communication phases.

### Performance

The partitioned backend shows wall-clock improvement on multi-core
machines for arrays larger than ~8x8.  For small arrays, the
interpreted backend may be faster due to lower dispatch overhead.

### Breaking changes

None.

### Dependencies

- Added `poolex ~> 1.2`
