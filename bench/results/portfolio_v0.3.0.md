# portfolio_v0.3.0

## Environment

- Host: Apple M1 Max, 10 cores, 64 GB
- Elixir: 1.19.5
- OTP: 28
- Workload: 25 equity instruments, each bought 10 at 10 and marked at 11
- Graph size: 101 nodes

| Job | Average | Memory |
| --- | ---: | ---: |
| one_price_full | 41.89 µs | 58.82 KB |
| one_price_incremental | 58.35 µs | 59.77 KB |
| one_trade_incremental | 75.83 µs | 72.77 KB |
| many_prices_incremental | 195.44 µs | 169.33 KB |
| full_reprice_incremental | 661.37 µs | 495.88 KB |

A single price change evaluated 3 nodes and skipped 98. On this
25-instrument book, that incremental epoch was still slower than a
plain Decimal full recalculation of unrealized P&L (58.35 µs vs
41.89 µs). Incremental evaluation wins on skipped work, not on this
small wall-clock comparison.
