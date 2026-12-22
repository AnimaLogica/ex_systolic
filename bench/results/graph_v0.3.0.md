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
| chain_100_full | 0.60 µs | 0.00005 MB |
| chain_1000_full | 3.15 µs | 0.00005 MB |
| chain_10000_full | 31.26 µs | 0.00005 MB |
| chain_100_incremental | 270.55 µs | 0.39 MB |
| chain_1000_incremental | 11380.15 µs | 10.77 MB |
| chain_10000_incremental | 1329569.21 µs | 780.20 MB |
| fanout_100_incremental | 879.57 µs | 2.05 MB |
| fanout_1000_incremental | 69198.67 µs | 192.27 MB |
| fanout_10000_incremental | 9576981.99 µs | 23804.47 MB |
| aggregate_100_incremental | 951.17 µs | 1.35 MB |
| aggregate_1000_incremental | 41904.52 µs | 100.81 MB |
| aggregate_10000_incremental | 5345300.25 µs | 11868.78 MB |
| chain_100_clocked | 19358.13 µs | 41.25 MB |
| chain_1000_clocked | 2622279.29 µs | 14681.51 MB |

On these synthetic graphs, incremental evaluation is slower than the
plain full loop. The engine pays for immutable node maps, reports, and
propagation. Clocked 1,000-node chains are slower still because they
need about one tick per node.
