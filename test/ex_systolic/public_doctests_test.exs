defmodule ExSystolic.PublicDoctestsTest do
  use ExUnit.Case, async: true

  doctest ExSystolic.Backend.LinkOps
  doctest ExSystolic.Examples.RunningTotal
  doctest ExSystolic.Incremental
  doctest ExSystolic.Incremental.Error
  doctest ExSystolic.Incremental.Trace
  doctest ExSystolic.IncrementalPE
  doctest ExSystolic.Space.Graph
end
