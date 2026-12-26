# portfolio_v0.3.0

## Environment

- Host: Apple M1 Max, 10 cores, 64 GB
- Elixir: 1.19.5
- OTP: 28
- ex_systolic: 0.3.0
- Measured: 2026-12-23

The book has 25 equities, which gives 101 nodes. Both ways return the same
realized, unrealized and total P&L, and the script checks that they agree.
The full calculation uses the finance functions without the engine. Times
are averages.

| Change | Trades for each equity | Incremental | Full |
| --- | ---: | ---: | ---: |
| One price | 1 | 16.4 µs | 58.7 µs |
| One trade | 1 | 24.1 µs | 53.6 µs |
| Ten prices | 1 | 61.4 µs | 52.0 µs |
| All prices | 1 | 135.9 µs | 54.8 µs |
| One price | 100 | 18.2 µs | 2,100 µs |
| One trade | 100 | 26.0 µs | 2,030 µs |
| Ten prices | 100 | 58.2 µs | 1,990 µs |
| All prices | 100 | 130 µs | 2,190 µs |

One price change evaluates 3 nodes.

With a single trade each, a full calculation is faster once about ten prices
change. With 100 trades each, incremental evaluation is faster in every case,
because the engine keeps each position and does not repeat its trades.
