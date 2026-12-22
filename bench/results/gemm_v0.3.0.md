# gemm_v0.3.0

Recorded at: 2026-12-22

## Environment

- Host: MacBook-Pro-2
- CPU: Apple M1 Max, 10 cores
- Memory: 64 GB
- Elixir: 1.19.5
- OTP: 28
- ex_systolic: 0.3.0

## GEMM after Phase 0 repairs

Same workload as the v0.2.0 baseline: square GEMM at 4x4, 8x8 and 16x16.

| Job | v0.2.0 average (µs) | v0.3.0 average (µs) | v0.3.0 memory |
| --- | ---: | ---: | ---: |
| gemm_4x4_interpreted | 2398.1 | 1160 | 1.18 MB |
| gemm_4x4_partitioned_tasks | 1637.2 | 1960 | 1.11 MB |
| gemm_4x4_partitioned_pool | 1708.7 | 2350 | 1.15 MB |
| gemm_8x8_interpreted | 21577.6 | 8240 | 13.65 MB |
| gemm_8x8_partitioned_tasks | 23144.6 | 13760 | 12.17 MB |
| gemm_8x8_partitioned_pool | 24851.7 | 15160 | 12.59 MB |
| gemm_16x16_interpreted | 557765.1 | 59340 | 244.43 MB |
| gemm_16x16_partitioned_tasks | 746643.0 | 130700 | 229.12 MB |
| gemm_16x16_partitioned_pool | 671272.6 | 104990 | 233.47 MB |

Interpreted and 8x8/16x16 partitioned jobs are faster than the baseline.
4x4 partitioned jobs are slower than the v0.2.0 baseline on this host.
