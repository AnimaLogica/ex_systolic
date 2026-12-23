defmodule ExSystolic.PublicDoctestsTest do
  use ExUnit.Case, async: true

  # Modules whose own test file runs their doctests.
  @tested_elsewhere [
    ExSystolic,
    ExSystolic.Backend.Partitioned,
    ExSystolic.Grid,
    ExSystolic.Link,
    ExSystolic.Space.Grid2D,
    ExSystolic.Trace
  ]

  doctest ExSystolic.Array
  doctest ExSystolic.Backend.Interpreted
  doctest ExSystolic.Backend.LinkOps
  doctest ExSystolic.Clock
  doctest ExSystolic.Examples.GEMM
  doctest ExSystolic.Examples.RunningTotal
  doctest ExSystolic.Incremental
  doctest ExSystolic.Incremental.Error
  doctest ExSystolic.Incremental.Trace
  doctest ExSystolic.IncrementalPE
  doctest ExSystolic.PE
  doctest ExSystolic.PE.MAC
  doctest ExSystolic.Space.Graph
  doctest ExSystolic.Tile
  doctest ExSystolic.TilePartitioner
  doctest ExSystolic.Trace.Event

  test "every module with examples runs them as doctests" do
    {:ok, modules} = :application.get_key(:ex_systolic, :modules)

    here =
      for %{tags: %{doctest: module}} <- __MODULE__.__ex_unit__().tests, uniq: true, do: module

    assert Enum.filter(modules, &examples?/1) -- (here ++ @tested_elsewhere) == []
  end

  defp examples?(module) do
    {:docs_v1, _, _, _, module_doc, _, docs} = Code.fetch_docs(module)

    [module_doc | Enum.map(docs, &elem(&1, 3))]
    |> Enum.any?(&(match?(%{"en" => <<_::binary>>}, &1) and &1["en"] =~ "iex>"))
  end
end
