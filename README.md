# ExSystolic

ExSystolic simulates systolic arrays in Elixir. Data moves between small processing elements (PEs) over links, one clock tick at a time, and the same inputs always give the same result.

[![CI](https://github.com/AnimaLogica/ex_systolic/actions/workflows/ci.yml/badge.svg)](https://github.com/AnimaLogica/ex_systolic/actions/workflows/ci.yml)
[![Module Version](https://img.shields.io/hexpm/v/ex_systolic.svg)](https://hex.pm/packages/ex_systolic)
[![Hex Docs](https://img.shields.io/badge/hexdocs-passing-blue.svg)](https://hexdocs.pm/ex_systolic)
[![Total Download](https://img.shields.io/hexpm/dt/ex_systolic.svg)](https://hex.pm/packages/ex_systolic)
[![License](https://img.shields.io/hexpm/l/ex_systolic.svg)](https://github.com/AnimaLogica/ex_systolic/blob/main/LICENSE)
[![Coverage Status](https://coveralls.io/repos/github/AnimaLogica/ex_systolic/badge.svg?branch=main)](https://coveralls.io/github/AnimaLogica/ex_systolic?branch=main)
[![Last Updated](https://img.shields.io/github/last-commit/AnimaLogica/ex_systolic.svg)](https://github.com/AnimaLogica/ex_systolic/commits/main)
[![Elixir](https://img.shields.io/badge/elixir-~%3E%201.18-purple.svg)](https://elixir-lang.org)

Use it to:

- **Run a clocked array.** Connect PEs in a grid or a directed acyclic graph, stream data in, and read the results. Tiles of a grid can run in parallel.
- **Update a graph incrementally.** Send new values or events, and only the affected nodes are evaluated again.
- **See every step.** A trace records each PE evaluation, with its state before and after.

It is a library for computation, not a spreadsheet engine, a reactive workflow system or a general DAG orchestrator.

The executable finance notebook is [`notebooks/positions_and_pnl.livemd`](notebooks/positions_and_pnl.livemd). It runs from a clone of this repository.

---


## Tutorial: What Is a Systolic Array?

### The Idea

A **systolic array** is a grid of processing elements (PEs) connected by communication channels called **links**. The name comes from the analogy with a heartbeat: data pulses through the array one **tick** at a time, in a regular, predictable rhythm.

Every PE executes the same simple operation every tick. Data arrives from neighbors, is processed, and is forwarded onward. There is no global state, no shared memory, and no coordination beyond the clock.

This makes systolic arrays:

- **Deterministic** -- same inputs always produce same outputs
- **Predictable** -- execution time is known in advance
- **Composable** -- the same PE tiles across arbitrarily large grids

### Why Systolic?

Many algorithms decompose into a repetitive local operation applied across a spatial layout. Matrix multiplication is the canonical example: each output element is the dot product of a row and a column, and the multiply-accumulate operation is the same everywhere.

### Tick Semantics

Every tick, each PE:

1. **Reads** its inputs (from neighbor links, produced by the previous tick)
2. **Computes** a pure function of its state + inputs
3. **Writes** outputs (to neighbor links, consumed by the next tick)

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

<!-- not run: project configuration -->
```elixir
def deps do
  [
    {:ex_systolic, "~> 0.3.0"}
  ]
end
```

Multiply two matrices on a 2x2 grid. `GEMM.west_streams/4` and
`GEMM.north_streams/4` add the skew described above:

```elixir
alias ExSystolic.{Array, Clock, Examples.GEMM, PE.MAC}

a = [[1, 2], [3, 4]]
b = [[5, 6], [7, 8]]

array =
  Array.new(rows: 2, cols: 2)
  |> Array.fill(MAC)
  |> Array.connect(:west_to_east)
  |> Array.connect(:north_to_south)
  |> Array.input(:west, GEMM.west_streams(a, 2, 2, 2))
  |> Array.input(:north, GEMM.north_streams(b, 2, 2, 2))

array |> Clock.run(ticks: 5) |> Array.result_matrix()
```

```text
[[19, 22], [43, 50]]
```

The parallel backend gives the same result:

```elixir
array
|> Clock.run(ticks: 5, backend: :partitioned, tile_rows: 1, tile_cols: 2)
|> Array.result_matrix()
```

```text
[[19, 22], [43, 50]]
```

### Run a graph

A graph connects named ports, so each node receives only what it needs:

```elixir
alias ExSystolic.Space.Graph

graph =
  Graph.new()
  |> Graph.add_node(:first)
  |> Graph.add_node(:second)
  |> Graph.add_input(:first, :west)
  |> Graph.add_input(:first, :north)
  |> Graph.add_input(:second, :north)
  |> Graph.connect({:first, :result}, {:second, :west})

# :first calculates 3 * 4. One tick later, :second multiplies that by 10.
Array.new(space: {Graph, graph})
|> Array.fill(MAC)
|> Array.materialize_links()
|> Array.input(:west, [{:first, [3]}])
|> Array.input(:north, [{:first, [4]}, {:second, [0, 10]}])
|> Clock.run(ticks: 2)
|> Array.result_map()
```

```text
%{first: 12, second: 120}
```

### Update a graph incrementally

`ExSystolic.Incremental` evaluates only the nodes affected by a change.
Here the total of the account is the opening balance of the group:

```elixir
alias ExSystolic.{Examples.RunningTotal, Incremental}

accounts =
  Graph.new()
  |> Graph.add_node(:account)
  |> Graph.add_node(:group)
  |> Graph.add_input(:account, :opening)
  |> Graph.add_input(:account, :amounts)
  |> Graph.connect({:account, :total}, {:group, :opening})

{:ok, engine} = Incremental.new(accounts, %{account: RunningTotal, group: RunningTotal})

{:ok, engine, report} =
  Incremental.run_epoch(engine, %{
    epoch: 1,
    updates: [
      %{type: :latest, node: :account, port: :opening, revision: 1, value: 100},
      %{type: :event, node: :account, port: :amounts, seq: 1, value: 25}
    ]
  })

{report.evaluated, Incremental.node_outputs(engine, :group)}
```

```text
{[:account, :group], {:ok, %{total: 125}}}
```

---

## Phase 1.5: Pluggable Space / Topology

By default, arrays live on a 2D rectangular grid implemented by
`ExSystolic.Space.Grid2D`.  The space is pluggable: you can supply a
custom space module that defines the coordinate system and neighbor
relationships.

The two equivalent ways to construct a 3x3 array are:

```elixir
alias ExSystolic.Space.Grid2D

# Classic API (backwards compatible)
classic = Array.new(rows: 3, cols: 3)

# Explicit space API
explicit = Array.new(space: {Grid2D, rows: 3, cols: 3})

classic == explicit
```

```text
true
```

A custom space implements the `ExSystolic.Space` behaviour:

<!-- not run: outline only -->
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
GEMM.run([[1, 2], [3, 4]], [[5, 6], [7, 8]])
```

```text
[[19, 22], [43, 50]]
```

Hand-checking: C[1][1] = 3*6 + 4*8 = 18 + 32 = 50.

---

## Real-World Example: Image Convolution with a Systolic Array

Convolution is a fundamental operation in image processing and neural networks. A 2D convolution applies a small kernel (filter) across an image -- this maps directly to a systolic array where each PE accumulates one pixel of the output.

Consider a 3x3 Sobel edge-detection kernel applied to a grayscale image. Each output pixel is the sum of element-wise products between the kernel and a 3x3 patch of the image.

<!-- not run: the image streams are not defined -->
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

This pattern -- streaming data through PEs that each hold part of a kernel -- generalizes to any sliding-window computation: blurring, sharpening, gradient computation, and even 1D convolutions in sequence models.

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

# Edge weights between three nodes, or :infinity if there is no edge.
distances = [[0, 4, 9], [:infinity, 0, 1], [2, :infinity, 0]]
columns = Enum.zip_with(distances, & &1)

# Pad with :infinity.  GEMM pads with 0, which here would mean a free route.
skew = fn rows ->
  for {row, i} <- Enum.with_index(rows), do: List.duplicate(:infinity, i) ++ row
end

n = length(distances)
rows_in = distances |> skew.() |> Enum.with_index(fn row, i -> {{i, 0}, row} end)
columns_in = columns |> skew.() |> Enum.with_index(fn column, j -> {{0, j}, column} end)

Array.new(rows: n, cols: n)
|> Array.fill(TropicalMAC)
|> Array.connect(:west_to_east)
|> Array.connect(:north_to_south)
|> Array.input(:west, rows_in)
|> Array.input(:north, columns_in)
|> Clock.run(ticks: 3 * n - 1)
|> Array.result_matrix()
```

```text
[[0, 4, 5], [3, 0, 1], [2, 6, 0]]
```

The route from node 0 to node 2 now costs 5, through node 1, instead of 9.
One round finds the best routes of up to two edges. Repeat it with the
result to allow longer routes.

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
| `ExSystolic.Grid` | Coordinate geometry and neighbor lookups |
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

Enable tracing to inspect every PE step. This continues the Quick Start:

```elixir
result = array |> Array.trace(true) |> Clock.run(ticks: 5)

# Events are stored newest first.
for event <- Enum.reverse(result.trace.events), event.coord == {1, 1} do
  {event.tick, event.inputs, event.state_after}
end
```

```text
[
  {0, %{west: :empty, north: :empty}, 0},
  {1, %{west: 0, north: 0}, 0},
  {2, %{west: 3, north: 6}, 18},
  {3, %{west: 4, north: 8}, 50},
  {4, %{west: 0, north: 0}, 50}
]
```

A full trace grows with every tick. For a long run, keep only the newest
events. Each PE records one event in a tick, so this keeps the last 2 ticks
of the 4 PEs:

```elixir
result = array |> Array.trace({:bounded, 8}) |> Clock.run(ticks: 1_000)
result.trace.events |> Enum.map(& &1.tick) |> Enum.uniq()
```

```text
[999, 998]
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
  def step(state, inputs, _tick, _context) do
    # PE.value/2 replaces a missing input with a default.
    west = ExSystolic.PE.value(Map.get(inputs, :west), 0)
    new_state = state + west
    {new_state, %{result: new_state, east: west}}
  end
end

Array.new(rows: 1, cols: 2)
|> Array.fill(MyPE)
|> Array.connect(:west_to_east)
|> Array.input(:west, [{{0, 0}, [1, 2, 3]}])
|> Clock.run(ticks: 4)
|> Array.result_matrix()
```

```text
[[6, 6]]
```

The PE does not know where it is in the array (the `context` map provides `coord` but the PE may ignore it), what its neighbors are doing, or what other PEs exist. This locality is what makes systolic arrays scale.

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

<!-- not run: project configuration -->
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
