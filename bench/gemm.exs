# GEMM regression benchmark.
#
#   mix run bench/gemm.exs
#   mix run bench/gemm.exs -- --baseline
#
# `--baseline` writes bench/results/gemm_v0.2.0_baseline.md.  It works only
# with version 0.2.0, so that later figures cannot replace the baseline.

Code.require_file("support.exs", __DIR__)

alias ExSystolic.{Array, Clock, Examples.GEMM, PE.MAC}

baseline? = "--baseline" in System.argv()
version = :ex_systolic |> Application.spec(:vsn) |> to_string()

if baseline? and version != "0.2.0" do
  IO.puts(:stderr, "--baseline needs ex_systolic 0.2.0, but this is #{version}")
  System.halt(1)
end

build_array = fn n ->
  a = for i <- 1..n, do: for(j <- 1..n, do: i + j)
  b = for i <- 1..n, do: for(j <- 1..n, do: i * j)

  Array.new(rows: n, cols: n)
  |> Array.fill(MAC)
  |> Array.connect(:west_to_east)
  |> Array.connect(:north_to_south)
  |> Array.input(:west, GEMM.west_streams(a, n, n, n))
  |> Array.input(:north, GEMM.north_streams(b, n, n, n))
end

jobs =
  [4, 8, 16]
  |> Enum.flat_map(fn n ->
    array = build_array.(n)
    ticks = 3 * n - 1
    tile = max(div(n, 2), 1)

    [
      {"gemm_#{n}x#{n}_interpreted",
       fn -> Clock.run(array, ticks: ticks, backend: :interpreted) end},
      {"gemm_#{n}x#{n}_partitioned_tasks",
       fn ->
         Clock.run(array,
           ticks: ticks,
           backend: :partitioned,
           tile_rows: tile,
           tile_cols: tile,
           dispatch: :tasks
         )
       end},
      {"gemm_#{n}x#{n}_partitioned_pool",
       fn ->
         Clock.run(array,
           ticks: ticks,
           backend: :partitioned,
           tile_rows: tile,
           tile_cols: tile,
           dispatch: :pool
         )
       end}
    ]
  end)
  |> Map.new()

suite =
  Benchee.run(jobs,
    warmup: 0.5,
    time: 2.5,
    memory_time: 0.5,
    print: [configuration: true, fast_warning: false]
  )

if baseline? do
  metadata = ExSystolic.Bench.Support.env_metadata()

  rows =
    suite.scenarios
    |> Enum.sort_by(& &1.name)
    |> Enum.map(fn scenario ->
      ips = scenario.run_time_data.statistics.ips
      avg_us = scenario.run_time_data.statistics.average / 1000
      mem = scenario.memory_usage_data.statistics.average
      "| #{scenario.name} | #{Float.round(ips, 2)} | #{Float.round(avg_us, 1)} | #{trunc(mem)} |"
    end)
    |> Enum.join("\n")

  body = """
  ## GEMM baseline (v0.2.0 engine, before Phase 0 repairs)

  Workload: square GEMM at 4x4, 8x8 and 16x16. Each job builds a fresh
  array in the setup of the benchmark file and then runs `Clock.run/2`
  for `3n - 1` ticks.

  | Job | IPS | Average (µs) | Average memory (bytes) |
  | --- | ---: | ---: | ---: |
  #{rows}
  """

  path = Path.join(__DIR__, "results/gemm_v0.2.0_baseline.md")
  ExSystolic.Bench.Support.write_report!(path, metadata, body)
  IO.puts("Wrote #{path}")
end
