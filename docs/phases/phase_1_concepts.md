# Phase 1 Concepts

## Systolic Arrays

A systolic array is a grid of processing elements (PEs) connected by
data-flow links. The term "systolic" comes from the analogy with the
pumping action of the heart: data pulses through the array in a regular
rhythm, one tick at a time.

### Why systolic?

The key insight is that many algorithms can be decomposed into a
repetitive local operation applied across a spatial layout. Matrix
multiplication is the canonical example: each output element is the
dot product of a row and a column, and the multiply-accumulate
operation is the same everywhere.

### Tick semantics

Every tick, each PE:
1. Reads its inputs (from neighbour links)
2. Computes a pure function of state + inputs
3. Writes outputs (to neighbour links)

The clock enforces a strict read-before-write order across the entire
array. This means no PE ever reads data produced in the same tick.

## Processing Elements

A PE is a state machine with a fixed interface:

- `init(opts)` -> initial state
- `step(state, inputs, tick, context)` -> `{new_state, outputs}`

This is deliberately minimal. The PE does not know:
- Where it is in the array (context provides `coord` but PE may ignore it)
- What its neighbours are doing
- What other PEs exist

This locality is what makes systolic arrays scale: adding more PEs
does not change any individual PE's behaviour.

### The MAC PE

The multiply-accumulate PE implements the core of matrix multiplication:

```
inputs:  west -> a, north -> b
state:   acc
outputs: east -> a, south -> b, result -> acc
```

The PE multiplies its two inputs, adds the product to the accumulator,
and forwards both inputs unchanged. This is the Kung-Leiserson
systolic array for matrix multiplication (1979).

The accumulator at PE (i, j) after k ticks of real data holds:

    C[i][j] = sum(A[i][m] * B[m][j], m = 0..k-1)

which is exactly the (i, j) entry of the matrix product C = A * B.

## Links

A link is a directed FIFO buffer connecting an output port of one PE
to an input port of another. Each link has:

- `from`: `{coord, port}` -- the source
- `to`: `{coord, port}` -- the destination
- `capacity`: maximum buffer size (default 1)
- `latency`: ticks between write and read availability (default 1)

With latency-1 (the default), a value written at tick T is readable
at tick T+1. The strict read-then-write order in the clock ensures
that a value is always consumed before the same link is written to
again.

## Grid

The grid provides coordinate geometry: neighbour lookups (north, south,
east, west), coordinate enumeration, and boundary checks. It is pure
geometry with no knowledge of PEs or data.

## Boundary Links

External data enters the array through boundary links. These are
ordinary Link structs whose `from` coordinate lies outside the grid:

- West boundary: `{-1, r}` with port `:east` feeds PE `{r, 0}` port `:west`
- North boundary: `{c, -1}` with port `:south` feeds PE `{0, c}` port `:north`

The Clock injects one value per tick from the input streams into each
boundary link, then PEs read from these links the same way they read
from internal links.

## Stream Skewing

For systolic GEMM, the input streams must be skewed:

- Row i of matrix A is delayed by i leading zeros before entering
  the west boundary at PE (i, 0).
- Column j of matrix B is delayed by j leading zeros before entering
  the north boundary at PE (0, j).

This ensures that element A[i][k] and element B[k][j] arrive at PE
(i, j) at the same tick, so their product contributes to C[i][j].

Without skewing, the data wavefronts would be misaligned and PEs
would compute incorrect partial sums.

## GraphBLAS Connection

GraphBLAS defines graph algorithms in terms of linear algebra over
semi-rings. The standard arithmetic semi-ring `(multiply: *, add: +)`
gives classical matrix multiplication. Other semi-rings give:

| Semi-ring | Multiply | Add | Application |
|-----------|----------|-----|-------------|
| Arithmetic | * | + | Matrix multiply |
| Boolean | AND | OR | Reachability |
| Tropical | + | min | Shortest paths |
| Counting | * | + | Path counting |

The ex_systolic PE behaviour is designed to support any semi-ring:
future phases can implement PEs that accept the semi-ring operations
as parameters, without changing the array, clock, or link infrastructure.

## Determinism

The entire execution is deterministic because:

1. All data structures are immutable
2. The tick order (inject, read, execute, write, record) is fixed
3. PE step functions are pure
4. No concurrency, no random scheduling, no IO during execution

Given the same array configuration and input streams, `Clock.run`
always produces the same result. This is a design requirement, not
an accident.
