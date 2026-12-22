# gemm_v0.2.0_baseline

Recorded at: 2026-12-22T10:35:34.877249Z

## Environment

- Host: MacBook-Pro-2
- Architecture: aarch64-apple-darwin25.2.0
- Schedulers: 10
- Elixir: 1.19.5
- OTP: 28 (ERTS 16.2)
- ex_systolic: 0.2.0

## GEMM baseline (v0.2.0 engine, before Phase 0 repairs)

Workload: square GEMM at 4x4, 8x8 and 16x16. Each job builds a fresh
array in the setup of the benchmark file and then runs `Clock.run/2`
for `3n - 1` ticks.

| Job | IPS | Average (µs) | Average memory (bytes) |
| --- | ---: | ---: | ---: |
| gemm_16x16_interpreted | 1.79 | 557765.1 | 556560636 |
| gemm_16x16_partitioned_pool | 1.49 | 671272.6 | 217241540 |
| gemm_16x16_partitioned_tasks | 1.34 | 746643.0 | 217355916 |
| gemm_4x4_interpreted | 417.0 | 2398.1 | 1113624 |
| gemm_4x4_partitioned_pool | 585.25 | 1708.7 | 787833 |
| gemm_4x4_partitioned_tasks | 610.8 | 1637.2 | 824152 |
| gemm_8x8_interpreted | 46.34 | 21577.6 | 20875912 |
| gemm_8x8_partitioned_pool | 40.24 | 24851.7 | 10022272 |
| gemm_8x8_partitioned_tasks | 43.21 | 23144.6 | 10112896 |

