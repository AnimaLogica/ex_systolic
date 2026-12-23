# graph_v0.3.0

## Environment

- Host: Apple M1 Max, 10 cores, 64 GB
- Elixir: 1.19.5
- OTP: 28
- ex_systolic: 0.3.0
- Measured: 2026-12-23

Each `incremental` job applies one update to an engine in which every node
already has a value. Each `full` job calculates every node with the same
functions, in topological order, from the same inputs. The script checks
that both give the same value for every node. Times are averages.

| Graph | Nodes evaluated | Incremental | Full | Incremental memory | Full memory |
| --- | ---: | ---: | ---: | ---: | ---: |
| Chain, 100 | 100 | 0.123 ms | 0.006 ms | 0.27 MB | 0.03 MB |
| Chain, 1,000 | 1,000 | 1.20 ms | 0.10 ms | 2.92 MB | 0.32 MB |
| Chain, 10,000 | 10,000 | 23.55 ms | 1.55 ms | 31.51 MB | 4.32 MB |
| Fan-out, 100 | 100 | 0.155 ms | 0.007 ms | 0.35 MB | 0.03 MB |
| Fan-out, 1,000 | 1,000 | 1.72 ms | 0.09 ms | 4.23 MB | 0.32 MB |
| Fan-out, 10,000 | 10,000 | 44.10 ms | 1.58 ms | 50.33 MB | 4.32 MB |
| Aggregation, all leaves, 102 | 102 | 0.181 ms | 0.013 ms | 0.37 MB | 0.03 MB |
| Aggregation, all leaves, 1,001 | 1,001 | 2.88 ms | 0.23 ms | 4.29 MB | 0.37 MB |
| Aggregation, all leaves, 10,005 | 10,005 | 49.88 ms | 3.10 ms | 49.37 MB | 4.89 MB |
| Aggregation, one leaf, 102 | 7 | 0.008 ms | 0.014 ms | 0.02 MB | 0.03 MB |
| Aggregation, one leaf, 1,001 | 10 | 0.011 ms | 0.196 ms | 0.03 MB | 0.37 MB |
| Aggregation, one leaf, 10,005 | 14 | 0.017 ms | 3.17 ms | 0.05 MB | 4.89 MB |

When every node changes, incremental evaluation is 12 to 28 times slower
than a full calculation. These functions do almost no work, so the figures
show the cost of the engine: about 1 to 5 µs for each node.

When one leaf changes, only its path to the root is evaluated. Incremental
evaluation is then about 2 times faster with 102 nodes, 18 times with 1,001,
and 185 times with 10,005.

A clocked chain runs for one tick per node: 11.38 ms for 100 nodes, and
1,647 ms for 1,000. The second figure comes from a single run.
