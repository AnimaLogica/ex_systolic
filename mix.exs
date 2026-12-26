defmodule ExSystolic.MixProject do
  use Mix.Project

  @source_url "https://github.com/AnimaLogica/ex_systolic"
  @version "0.3.0"

  def project do
    [
      app: :ex_systolic,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "A BEAM-native systolic array simulator -- clocked spatial dataflow with explicit ticks, links, and processing elements.",
      package: package(),
      docs: docs(),
      test_coverage: [
        tool: ExCoveralls,
        threshold: 90
      ],
      dialyzer: [
        plt_local_path: "priv/plts/local.plt",
        plt_core_path: "priv/plts/core.plt"
      ],
      aliases: [
        "test.ci": &test_ci/1
      ]
    ]
  end

  def cli do
    [
      preferred_envs: [
        coveralls: :test,
        "coveralls.detail": :test,
        "coveralls.post": :test,
        "coveralls.html": :test
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {ExSystolic.Application, []}
    ]
  end

  defp package do
    [
      maintainers: ["Thanos Vassilakis"],
      licenses: ["Apache-2.0"],
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/main/CHANGELOG.md",
        "Coveralls" => "https://coveralls.io/github/AnimaLogica/ex_systolic"
      },
      files: ~w(lib mix.exs README.md LICENSE CHANGELOG.md .formatter.exs)
    ]
  end

  defp docs do
    [
      main: "readme",
      source_url: @source_url,
      source_ref: "v#{@version}",
      extras: [
        "README.md": [title: "README"],
        "CHANGELOG.md": [title: "Changelog"],
        LICENSE: [title: "License"],
        "docs/tutorials/building_a_graph.md": [title: "Building a Graph"],
        "docs/tutorials/incremental_evaluation_and_epochs.md": [
          title: "Incremental Evaluation and Epochs"
        ],
        "docs/tutorials/building_financial_pes.md": [title: "Building Financial PEs"],
        "docs/tutorials/reading_traces_and_measuring.md": [
          title: "Reading Traces and Measuring Your Graph"
        ],
        "notebooks/positions_and_pnl.livemd": [title: "Positions and P&L"],
        "notebooks/introduction_to_systolic_arrays.livemd": [
          title: "Introduction to Systolic Arrays"
        ],
        "docs/phases/v0.3.0_design.md": [title: "v0.3.0 Design Note"],
        "docs/phases/v0.3.0_final_report.md": [title: "v0.3.0 Final Report"]
      ],
      groups_for_modules: [
        Core: [
          ExSystolic,
          ExSystolic.Application,
          ExSystolic.Grid,
          ExSystolic.Link,
          ExSystolic.PE,
          ExSystolic.Array,
          ExSystolic.Clock,
          ExSystolic.Trace
        ],
        Space: [
          ExSystolic.Space,
          ExSystolic.Space.Grid2D,
          ExSystolic.Space.Graph
        ],
        Incremental: [
          ExSystolic.Incremental,
          ExSystolic.IncrementalPE,
          ExSystolic.Incremental.Error,
          ExSystolic.Incremental.Trace,
          ExSystolic.Incremental.Trace.Event
        ],
        "Processing Elements": [ExSystolic.PE.MAC],
        Backends: [
          ExSystolic.Backend,
          ExSystolic.Backend.LinkOps,
          ExSystolic.Backend.Interpreted,
          ExSystolic.Backend.Partitioned,
          ExSystolic.Backend.PoolexWorker
        ],
        Tiles: [
          ExSystolic.Tile,
          ExSystolic.TilePartitioner
        ],
        Examples: [ExSystolic.Examples.GEMM, ExSystolic.Examples.RunningTotal]
      ]
    ]
  end

  defp deps do
    [
      {:ex_doc, "~> 0.37", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: :dev, runtime: false},
      {:dialyxir, "~> 1.4", only: :dev, runtime: false},
      {:excoveralls, "~> 0.18", only: :test},
      {:stream_data, "~> 1.2", only: [:test, :dev]},
      {:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false},
      {:benchee, "~> 1.3", only: :dev, runtime: false},
      {:telemetry, "~> 1.0"},
      {:poolex, "~> 1.2"}
    ]
  end

  defp test_ci(_) do
    steps = [
      # ["precommit", :dev],
      {"compile --warnings-as-errors", :dev},
      {"format --check-formatted", :dev},
      {"credo --strict", :dev},
      # {"sobelow --config", :dev},
      {"dialyzer", :dev},
      {"test --cover", :test},
      {"docs --warnings-as-errors", :dev}
    ]

    Enum.each(steps, fn {task, env} ->
      Mix.shell().info(IO.ANSI.format([:bright, "==> mix #{task}", :reset]))

      mix_executable =
        System.find_executable("mix") ||
          Mix.raise("Could not find `mix` executable on PATH")

      {_, exit_code} =
        System.cmd(mix_executable, String.split(task),
          env: [{"MIX_ENV", to_string(env)}],
          into: IO.stream(:stdio, :line),
          stderr_to_stdout: true
        )

      if exit_code != 0 do
        Mix.raise("mix #{task} failed (exit code #{exit_code})")
      end
    end)

    Mix.shell().info(
      IO.ANSI.format([:green, :bright, "\nAll verification checks passed!", :reset])
    )
  end
end
