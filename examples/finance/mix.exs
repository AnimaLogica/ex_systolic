defmodule ExSystolic.Examples.Finance.MixProject do
  use Mix.Project

  def project do
    [
      app: :ex_systolic_finance,
      version: "0.3.0",
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      elixirc_paths: elixirc_paths(Mix.env()),
      test_coverage: [summary: [threshold: 90]]
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:ex_systolic, path: "../.."},
      {:decimal, "~> 2.0"},
      {:benchee, "~> 1.3", only: :dev, runtime: false}
    ]
  end
end
