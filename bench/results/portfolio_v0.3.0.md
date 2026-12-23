# portfolio_v0.3.0

## Environment

- Host: Apple M1 Max, 10 cores, 64 GB
- Elixir: 1.19.5
- OTP: 28
- Workload: 25 equity instruments, each bought 10 at 10 and marked at 11
- Graph size: 101 nodes

| Job | Average | Memory |
| --- | ---: | ---: |
| one_price_full | 44.24 µs | 58.82 KB |
| one_price_incremental | 17.65 µs | 25.79 KB |
| one_trade_incremental | 25.11 µs | 37.91 KB |
| many_prices_incremental | 60.10 µs | 101.63 KB |
| full_reprice_incremental | 132.85 µs | 237.38 KB |

A single price change evaluated 3 nodes and skipped 98. The incremental
epoch took 17.65 µs, compared with 44.24 µs for the full calculation.

The full calculation covers only unrealized P&L. The incremental epoch
also keeps realized P&L and the portfolio total up to date.
