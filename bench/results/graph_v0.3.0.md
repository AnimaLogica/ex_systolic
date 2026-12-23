# graph_v0.3.0

## Environment

- Host: Apple M1 Max, 10 cores, 64 GB
- Elixir: 1.19.5
- OTP: 28
- ex_systolic: 0.3.0

Incremental jobs apply one epoch to a prebuilt engine. Full jobs are a
plain Elixir loop that copies a value `n` times. Clocked jobs run a
latency-1 chain for `n` ticks.

| Job | Average | Memory |
| --- | ---: | ---: |
| chain_100_full | 0.38 µs | 0.00005 MB |
| chain_1000_full | 3.17 µs | 0.00005 MB |
| chain_10000_full | 33.6 µs | 0.00005 MB |
| chain_100_incremental | 0.100 ms | 0.27 MB |
| chain_1000_incremental | 1.18 ms | 2.95 MB |
| chain_10000_incremental | 23.41 ms | 31.68 MB |
| fanout_100_incremental | 0.138 ms | 0.35 MB |
| fanout_1000_incremental | 1.85 ms | 4.22 MB |
| fanout_10000_incremental | 38.56 ms | 50.07 MB |
| aggregate_100_incremental | 0.175 ms | 0.38 MB |
| aggregate_1000_incremental | 2.65 ms | 4.61 MB |
| aggregate_10000_incremental | 58.87 ms | 54.64 MB |
| chain_100_clocked | 19.25 ms | 41.17 MB |
| chain_1000_clocked | 2798.96 ms | 14683.25 MB |

The `full` job copies a value and does no node work, so it is a lower
bound and not a full recalculation. Every incremental job evaluates every
node, which is the least favourable case.

Clocked 1,000-node chains are slower because they need about one tick per
node.
