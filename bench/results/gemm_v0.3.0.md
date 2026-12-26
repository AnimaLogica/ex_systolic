# gemm_v0.3.0

## Environment

- Host: Apple M1 Max, 10 cores, 64 GB
- Elixir: 1.19.5
- OTP: 28
- ex_systolic: 0.3.0
- Measured: 2026-12-23

Square matrix multiplication, the same work as the v0.2.0 baseline. Times
are averages.

| Job | v0.2.0 | v0.3.0 | v0.3.0 memory |
| --- | ---: | ---: | ---: |
| gemm_4x4_interpreted | 2.40 ms | 0.66 ms | 0.67 MB |
| gemm_4x4_partitioned_tasks | 1.64 ms | 0.99 ms | 0.66 MB |
| gemm_4x4_partitioned_pool | 1.71 ms | 2.01 ms | 0.66 MB |
| gemm_8x8_interpreted | 21.58 ms | 4.22 ms | 5.85 MB |
| gemm_8x8_partitioned_tasks | 23.14 ms | 6.18 ms | 5.16 MB |
| gemm_8x8_partitioned_pool | 24.85 ms | 7.25 ms | 5.15 MB |
| gemm_16x16_interpreted | 557.77 ms | 44.89 ms | 50.21 MB |
| gemm_16x16_partitioned_tasks | 746.64 ms | 46.94 ms | 43.33 MB |
| gemm_16x16_partitioned_pool | 671.27 ms | 61.44 ms | 43.27 MB |

Every job is faster than v0.2.0 except 4x4 with the pool.

The interpreted backend is still the fastest at every size. A MAC step is
so short that sending tiles between processes costs more than it saves.
Memory figures cover only the calling process.
