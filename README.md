# ExSystolic

A BEAM-native systolic array simulator -- a **clocked spatial dataflow simulator** with explicit time (ticks), explicit data movement (links), and local processing elements (PEs).

[![CI](https://github.com/thanos/ex_systolic/actions/workflows/ci.yml/badge.svg)](https://github.com/thanos/ex_systolic/actions/workflows/ci.yml)
[![Module Version](https://img.shields.io/hexpm/v/ex_systolic.svg)](https://hex.pm/packages/ex_systolic)
[![Hex Docs](https://img.shields.io/badge/hexdocs-passing-blue.svg)](https://hexdocs.pm/ex_systolic)
[![Total Download](https://img.shields.io/hexpm/dt/ex_systolic.svg)](https://hex.pm/packages/ex_systolic)
[![License](https://img.shields.io/hexpm/l/ex_systolic.svg)](https://github.com/thanos/ex_systolic/blob/main/LICENSE)
[![Coverage Status](https://coveralls.io/repos/github/thanos/ex_systolic/badge.svg?branch=main)](https://coveralls.io/github/thanos/ex_systolic?branch=main)
[![Last Updated](https://img.shields.io/github/last-commit/thanos/ex_systolic.svg)](https://github.com/thanos/ex_systolic/commits/main)
[![Elixir](https://img.shields.io/badge/elixir-~%3E%201.18-purple.svg)](https://elixir-lang.org)

This is a systolic array: data pulses through local processors in a regular rhythm, like blood through a heart. v0.3.0 also supports deterministic incremental evaluation of directed acyclic graphs. It is not a spreadsheet engine, a reactive workflow system, or a general DAG orchestrator.

The executable finance notebook is [`notebooks/positions_and_pnl.livemd`](notebooks/positions_and_pnl.livemd). It runs from a clone of this repository.

---


## Tutorial: What Is a Systolic Array?

### The Idea

A **systolic array** is a grid of processing elements (PEs) connected by communication channels called **links**. The name comes from the analogy with a heartbeat: data pulses through the array one **tick** at a time, in a regular, predictable rhythm.

Every PE executes the same simple operation every tick. Data arrives from neighbours, is processed, and is forwarded onward. There is no global state, no shared memory, and no coordination beyond the clock.

This makes systolic arrays:

- **Deterministic** -- same inputs always produce same outputs
- **Predictable** -- execution time is known in advance
- **Composable** -- the same PE tiles across arbitrarily large grids

### Why Systolic?

Many algorithms decompose into a repetitive local operation applied across a spatial layout. Matrix multiplication is the canonical example: each output element is the dot product of a row and a column, and the multiply-accumulate operation is the same everywhere.

### Tick Semantics

Every tick, each PE:

1. **Reads** its inputs (from neighbour links, produced by the previous tick)
2. **Computes** a pure function of its state + inputs
3. **Writes** outputs (to neighbour links, consumed by the next tick)

The clock enforces a strict read-before-write order across the entire array. No PE ever reads data produced in the same tick. This is the fundamental correctness guarantee.

### The MAC Processing Element

The multiply-accumulate (MAC) PE is the classic systolic PE (Kung & Leiserson, 1979):

```
inputs:  west -> a, north -> b
state:   acc (accumulator)
outputs: east -> a, south -> b, result -> acc
```

The PE multiplies its two inputs, adds the product to the accumulator, and forwards both inputs unchanged. The accumulator at PE (i, j) after k ticks of real data holds:

```
C[i][j] = A[i][0]*B[0][j] + A[i][1]*B[1][j] + ... + A[i][k-1]*B[k-1][j]
```

which is exactly the (i, j) entry of the matrix product C = A * B.

### Stream Skewing

For systolic GEMM, the input streams must be **skewed** so data arrives at each PE at the right tick:

- Row i of A is delayed by i leading zeros before entering the west boundary at PE (i, 0)
- Column j of B is delayed by j leading zeros before entering the north boundary at PE (0, j)

This ensures that element A[i][k] and element B[k][j] arrive at PE (i, j) simultaneously. Without skewing, the data wavefronts would be misaligned and PEs would compute incorrect partial sums.

### Links

A link is a directed FIFO buffer connecting an output port of one PE to an input port of another. With the default latency-1, a value written at tick T is readable at tick T+1. The strict read-then-write order ensures a value is always consumed before the same link is written to again.

### The GraphBLAS Connection

GraphBLAS defines graph algorithms in terms of linear algebra over **semi-rings**. The standard arithmetic semi-ring `(multiply: *, add: +)` gives classical matrix multiplication. Other semi-rings give different algorithms:

| Semi-ring | Multiply | Add | Application |
|-----------|----------|-----|-------------|
| Arithmetic | `*` | `+` | Matrix multiply |
| Boolean | `AND` | `OR` | Reachability |
| Tropical | `+` | `min` | Shortest paths |
| Counting | `*` | `+` | Path counting |

The ex_systolic PE behaviour is designed to support any semi-ring: future phases can implement PEs that accept semi-ring operations as parameters, without changing the array, clock, or link infrastructure.

### Determinism

The entire execution is deterministic because:

1. All data structures are immutable
2. The tick order (advance, inject, read, execute, collect, write, record) is fixed and documented as the BSP contract
3. PE step functions are pure (side effects are forbidden by contract)
4. The partitioned backend uses `ordered: true` dispatch and sorts trace events by `{tick, coord}`

Given the same array configuration and input streams, `Clock.run` always produces the same result -- whether using the interpreted or partitioned backend. This is a design requirement, verified by conformance tests.

---

## Quick Start

Add `ex_systolic` to your dependencies:

```elixir
def deps do
  [
    {:ex_systolic, "~> 0.3.0"}
  ]
end
```

Then:

```elixir
alias ExSystolic.{Array, Clock, PE.MAC}

array =
  Array.new(rows: 2, cols: 2)
  |> Array.fill(MAC)
  |> Array.connect(:west_to_east)
  |> Array.connect(:north_to_south)
  |> Array.input(:west, [{{0, 0}, [1, 2]}, {{1, 0}, [3, 4]}])
  |> Array.input(:north, [{{0, 0}, [5, 7]}, {{0, 1}, [6, 8]}])

result = Clock.run(array, ticks: 5)

# Or use the parallel backend for larger arrays
result = Clock.run(array, ticks: 5, backend: :partitioned)
result = Clock.run(array, ticks: 5, backend: :partitioned, tile_rows: 2, tile_cols: 2)
result = Clock.run(array, ticks: 5, backend: :partitioned, dispatch: :pool)
```

---

## Phase 1.5: Pluggable Space / Topology

By default, arrays live on a 2D rectangular grid implemented by
`ExSystolic.Space.Grid2D`.  This behaviour is pluggable: you can supply a
custom space module that defines the coordinate system and neighbour
relationships.

The two equivalent ways to construct a 3x3 array are:

```elixir
alias ExSystolic.Space.Grid2D

# Classic API (backwards compatible)
array = Array.new(rows: 3, cols: 3)

# Explicit space API
array = Array.new(space: {Grid2D, rows: 3, cols: 3})
```

A custom space implements the `ExSystolic.Space` behaviour:

```elixir
defmodule MySpace do
  @behaviour ExSystolic.Space

  @impl true
  def normalize(coord), do: {:ok, coord}

  @impl true
  def neighbors(coord, opts), do: ...

  @impl true
  def ports(coord, opts), do: ...

  @impl true
  def coords(opts), do: ...

  @impl true
  def links(opts, direction), do: ...
end
```

Phase 1.5 added the Space abstraction. Phase 2 added the `links/2`
callback so that `Array.connect/2` delegates topology-specific link
construction (including boundary links) to the Space module. Execution
is still strictly tick-based and deterministic; only the topology is
pluggable.

---

## Simple Example: 2x2 Matrix Multiplication

The `ExSystolic.Examples.GEMM` module provides a ready-made systolic GEMM:

```elixir
iex> alias ExSystolic.Examples.GEMM
iex> A = [[1, 2], [3, 4]]
iex> B = [[5, 6], [7, 8]]
iex> GEMM.run(A, B)
[[19, 22], [43, 50]]
```

Hand-checking: C[1][1] = 3*6 + 4*8 = 18 + 32 = 50.

---

## Real-World Example: Image Convolution with a Systolic Array

Convolution is a fundamental operation in image processing and neural networks. A 2D convolution applies a small kernel (filter) across an image -- this maps directly to a systolic array where each PE accumulates one pixel of the output.

Consider a 3x3 Sobel edge-detection kernel applied to a grayscale image. Each output pixel is the sum of element-wise products between the kernel and a 3x3 patch of the image.

```elixir
defmodule SobelPE do
  @behaviour ExSystolic.PE

  @impl true
  def init(opts), do: Keyword.get(opts, :kernel_row, [])

  @impl true
  def step(kernel_row, inputs, _tick, _context) do
    pixel = ExSystolic.PE.value(Map.get(inputs, :north), 0)

    partial = Enum.zip(kernel_row, pixel)
    |> Enum.map(fn {k, p} -> k * p end)
    |> Enum.sum()

    outputs = %{south: pixel, partial: partial}
    {kernel_row, outputs}
  end
end

# Build a systolic array that streams image rows through PEs
# Each PE holds one row of the 3x3 kernel and computes partial products
alias ExSystolic.{Array, Clock}

kernel = [
  [-1, 0, 1],
  [-2, 0, 2],
  [-1, 0, 1]
]

# Create one PE per kernel row, connected vertically
array =
  Array.new(rows: 3, cols: 1)
  |> Array.fill(SobelPE, %{
    {0, 0} => [kernel_row: Enum.at(kernel, 0)],
    {1, 0} => [kernel_row: Enum.at(kernel, 1)],
    {2, 0} => [kernel_row: Enum.at(kernel, 2)]
  })
  |> Array.connect(:north_to_south)
  |> Array.input(:north, [{{0, 0}, image_row_stream}])

result = Clock.run(array, ticks: image_width + 3)
```

This pattern -- streaming data through PEs that each hold part of a kernel -- generalises to any sliding-window computation: blurring, sharpening, gradient computation, and even 1D convolutions in sequence models.

---

## Real-World Example: Shortest Paths (Tropical Semi-ring)

The tropical semi-ring `(multiply: +, add: min)` turns matrix multiplication into shortest-path computation. Given an adjacency matrix D where D[i][j] is the edge weight from node i to node j, the matrix product under the tropical semi-ring gives the shortest 2-hop paths. Repeated squaring gives all-pairs shortest paths.

```elixir
defmodule TropicalMAC do
  @behaviour ExSystolic.PE

  @impl true
  def init(_opts), do: :infinity

  @impl true
  def step(acc, inputs, _tick, _context) do
    a = Map.get(inputs, :west)
    b = Map.get(inputs, :north)

    a_val = if is_nil(a) or a == :empty, do: :infinity, else: a
    b_val = if is_nil(b) or b == :empty, do: :infinity, else: b

    product = if a_val == :infinity or b_val == :infinity do
      :infinity
    else
      a_val + b_val
    end

    new_acc = min(acc, product)

    outputs = %{result: new_acc}
    outputs = if ExSystolic.PE.present?(a), do: Map.put(outputs, :east, a), else: outputs
    outputs = if ExSystolic.PE.present?(b), do: Map.put(outputs, :south, b), else: outputs

    {new_acc, outputs}
  end
end

# Compute all-pairs shortest paths via repeated squaring
# adjacency_matrix[i][j] = edge weight, or :infinity if no edge
alias ExSystolic.{Array, Clock, Examples.GEMM}

n = length(adjacency_matrix)
ticks = 3 * n - 1

array =
  Array.new(rows: n, cols: n)
  |> Array.fill(TropicalMAC)
  |> Array.connect(:west_to_east)
  |> Array.connect(:north_to_south)
  |> Array.input(:west, GEMM.west_streams(adjacency_matrix, n, n, n))
  |> Array.input(:north, GEMM.north_streams(adjacency_matrix, n, n, n))

# One round gives 2-hop shortest paths
result = Clock.run(array, ticks: ticks)
two_hop_distances = Array.result_matrix(result)
```

This demonstrates how swapping the semi-ring operations transforms the same systolic architecture from matrix multiplication into graph algorithms -- the core insight behind GraphBLAS.

---

## Architecture

```
                  north boundary
                       |
                       v
    west boundary -> [ PE ] --east--> [ PE ] --east--> ...
                       |               |
                      south           south
                       |               |
                       v               v
                     [ PE ] --east--> [ PE ] --east--> ...
                       .               .
                       .               .
```

Each PE is a pure state machine. Each link is a FIFO buffer. The clock drives execution tick by tick in a strict order:

1. **ADVANCE** values in flight, reducing their remaining delay
2. **INJECT** external inputs into boundary links
3. **READ** all ready link values
4. **EXECUTE** all PE step functions
5. **COLLECT** all PE outputs
6. **WRITE** PE outputs into link buffers (readable from the next tick)
7. **RECORD** trace events (if tracing is enabled)

### Module Map

| Module | Role |
|--------|------|
| `ExSystolic` | Top-level entry point and version |
| `ExSystolic.Application` | Supervision tree (TaskSupervisor, Poolex pool) |
| `ExSystolic.Grid` | Coordinate geometry and neighbour lookups |
| `ExSystolic.Space` | Pluggable space / topology behaviour |
| `ExSystolic.Space.Grid2D` | Default 2D rectangular space implementation |
| `ExSystolic.Space.Graph` | Directed acyclic graph topology |
| `ExSystolic.IncrementalPE` | Behaviour for incremental graph PEs |
| `ExSystolic.Incremental` | Deterministic incremental epoch engine |
| `ExSystolic.Link` | FIFO communication channels between PE ports |
| `ExSystolic.PE` | Behaviour for processing elements; `value/2`, `present?/2` helpers |
| `ExSystolic.PE.MAC` | Multiply-accumulate PE |
| `ExSystolic.Array` | Array construction: fill, connect, input, results |
| `ExSystolic.Clock` | Tick-by-tick execution driver |
| `ExSystolic.Trace` | Optional execution trace recording and querying |
| `ExSystolic.Backend` | Backend behaviour and BSP contract |
| `ExSystolic.Backend.LinkOps` | Shared link buffer operations (inject, drain, write) |
| `ExSystolic.Backend.Interpreted` | Single-process reference backend |
| `ExSystolic.Backend.Partitioned` | Tile-based parallel backend (`:tasks` or `:pool` dispatch) |
| `ExSystolic.Backend.PoolexWorker` | GenServer worker for Poolex dispatch |
| `ExSystolic.Tile` | Tile data structure for partitioned execution |
| `ExSystolic.TilePartitioner` | Splits array into rectangular tiles |
| `ExSystolic.Examples.GEMM` | General matrix multiply (demo/reference) |
| `ExSystolic.Examples.RunningTotal` | Example incremental PE with both port kinds |

---

## Tracing

Enable tracing to inspect every PE step at every tick:

```elixir
array =
  Array.new(rows: 2, cols: 2)
  |> Array.fill(MAC)
  |> Array.connect(:west_to_east)
  |> Array.connect(:north_to_south)
  |> Array.input(:west, ...)
  |> Array.input(:north, ...)
  |> Array.trace(true)

result = Clock.run(array, ticks: 5)

for event <- result.trace.events do
  IO.puts("Tick #{event.tick} PE#{inspect(event.coord)}: " <>
    "inputs=#{inspect(event.inputs)} " <>
    "#{event.state_before} -> #{event.state_after}")
end
```

---

## Custom Processing Elements

Any module implementing the `ExSystolic.PE` behaviour can be used as a PE:

```elixir
defmodule MyPE do
  @behaviour ExSystolic.PE

  @impl true
  def init(opts), do: Keyword.get(opts, :initial, 0)

  @impl true
  def step(state, inputs, tick, context) do
    # Pure function: state + inputs -> {new_state, outputs}
    # Use PE.value/2 to handle :empty / nil inputs idiomatically
    west_val = ExSystolic.PE.value(Map.get(inputs, :west), 0)
    {new_state, %{result: new_state, east: west_val}}
  end
end

array =
  Array.new(rows: 2, cols: 2)
  |> Array.fill(MyPE)
  |> Array.connect(:west_to_east)
```

The PE does not know where it is in the array (the `context` map provides `coord` but the PE may ignore it), what its neighbours are doing, or what other PEs exist. This locality is what makes systolic arrays scale.

---

## Tutorials

- [Building a Graph](docs/tutorials/building_a_graph.md)
- [Incremental Evaluation and Epochs](docs/tutorials/incremental_evaluation_and_epochs.md)
- [Building Financial PEs](docs/tutorials/building_financial_pes.md)
- [Reading Traces and Measuring Your Graph](docs/tutorials/reading_traces_and_measuring.md)

## Roadmap

### v0.3.0 — Deterministic graph dataflow

- Engine repairs for fan-out, latency, and graph construction
- `ExSystolic.Space.Graph`
- Incremental epochs in the interpreted backend
- Finance positions and P&L example

### v0.4.0 — Partitioned graphs

- Deterministic graph partitioning
- Concurrent evaluation of independent nodes
- Barrier per topological level
- Worker failure handling
- Output and trace equality with the interpreted engine
- Sampled tracing and trace sinks

### v0.5.0 — Algebraic and sparse computation

- Semirings, sparse inputs, reachability, shortest paths

### v0.6.0 — Hierarchical dataflow

- Subgraph composition, account and portfolio hierarchies

### v0.7.0 — High-performance execution

- Locality, and native or Nx acceleration where justified

---

## References

### Foundational Papers

- **H. T. Kung and C. E. Leiserson**, "Systolic Arrays (for VLSI)," in *Sparse Matrix Proceedings*, 1979. -- The original systolic array paper.
- **H. T. Kung**, "Why Systolic Architectures?," *IEEE Computer*, 1982. -- The motivation and design philosophy.

### GraphBLAS

- **J. Kepner et al.**, "Mathematical Foundations of the GraphBLAS," *IEEE HPEC*, 2016. -- The mathematical specification.
- **T. Mattson et al.**, "The GraphBLAS C API Specification," 2017. -- The C API that defines the standard.
- [GraphBLAS.org](https://graphblas.org) -- The official GraphBLAS resource page.

### Systolic Arrays in Practice

- **S. V. Rajopadhye**, "Systolic Arrays," in *Encyclopedia of Parallel Computing*, 2011. -- Comprehensive survey.
- **Google TPU** -- The Tensor Processing Unit uses a large systolic array for matrix multiplication in production ML workloads. See: N. P. Jouppi et al., "In-Datacenter Performance Analysis of a Tensor Processing Unit," *ISCA*, 2017.

### Elixir & BEAM

- **J. Armstrong**, "Making Reliable Distributed Systems in the Presence of Software Errors," 2003. -- The Erlang/OTP design philosophy that inspires ex_systolic's emphasis on correctness over raw speed.
- [The Elixir School of Stream Data](https://elixirschool.com/blog/using-streamdata-for-property-based-testing/) -- Property-based testing with StreamData, which ex_systolic uses extensively.

---

## Installation

```elixir
def deps do
  [
    {:ex_systolic, "~> 0.3.0"}
  ]
end
```

Documentation can be found at [https://hexdocs.pm/ex_systolic](https://hexdocs.pm/ex_systolic).

---

## License

Apache 2.0 -- see [LICENSE](LICENSE) for details.
