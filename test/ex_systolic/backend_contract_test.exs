defmodule ExSystolic.BackendContractTest do
  use ExUnit.Case, async: true

  alias ExSystolic.{Array, Clock, PE.MAC}

  # Runs the code printed in the `ExSystolic.Backend` documentation, so the
  # published example cannot drift from the contract.
  test "the documented custom backend matches the interpreted backend" do
    {:docs_v1, _, _, _, %{"en" => doc}, _, _} = Code.fetch_docs(ExSystolic.Backend)
    [source] = Regex.run(~r/^    defmodule SequentialBackend do\n.*?^    end$/ms, doc)
    [{backend, _bytecode}] = Code.compile_string(source)

    array =
      Array.new(rows: 2, cols: 2)
      |> Array.fill(MAC)
      |> Array.connect(:west_to_east)
      |> Array.connect(:north_to_south)
      |> Array.input(:west, [{{0, 0}, [1, 2]}, {{1, 0}, [0, 3, 4]}])
      |> Array.input(:north, [{{0, 0}, [5, 7]}, {{0, 1}, [0, 6, 8]}])
      |> Array.trace(true)

    result = backend.run(array, ticks: 5)

    assert Array.result_matrix(result) == [[19, 22], [43, 50]]
    assert result == Clock.run(array, ticks: 5)
  end
end
