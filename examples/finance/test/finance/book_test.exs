defmodule ExSystolic.Examples.Finance.BookTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Examples.Finance.{Book, Money}
  alias ExSystolic.Incremental

  doctest Book

  defp buy(id, quantity, price) do
    Book.event({:position, id}, :trades, 1, %{side: :buy, quantity: quantity, price: price})
  end

  test "an option without a strike is rejected" do
    assert_raise ArgumentError, ~s(option "OPT" has no :strike), fn ->
      Book.new([%{id: "OPT", kind: :option}])
    end
  end

  test "the multiplier is 1 for an equity and 100 for an option" do
    {:ok, engine} =
      Book.new([%{id: "EQ", kind: :equity}, %{id: "OPT", kind: :option, strike: 50}])

    updates = [buy("EQ", 2, 10), buy("OPT", 1, 2)]
    {:ok, engine, _report} = Incremental.run_epoch(engine, %{epoch: 1, updates: updates})

    for {id, cost} <- [{"EQ", 20}, {"OPT", 200}] do
      {:ok, position} = Incremental.node_state(engine, {:position, id})
      assert Money.eq?(position.cost_basis, Money.d(cost))
    end
  end

  test "an instrument that has never traded counts as zero" do
    {:ok, engine} = Book.new([%{id: "A", kind: :equity}, %{id: "B", kind: :equity}])
    updates = [buy("A", 10, 5), Book.latest({:valuation, "A"}, :price, 1, 6)]
    {:ok, engine, _report} = Incremental.run_epoch(engine, %{epoch: 1, updates: updates})

    {:ok, totals} = Incremental.node_outputs(engine, :portfolio)
    assert Money.eq?(totals.total, Money.d(10))
    assert totals.unpriced == []
  end

  test "an invalid expiry abandons the epoch" do
    {:ok, engine} = Book.new([%{id: "OPT", kind: :option, strike: 50}])
    update = Book.event({:lifecycle, "OPT"}, :expiry, 1, %{bad: true})

    assert {:error, error} = Incremental.run_epoch(engine, %{epoch: 1, updates: [update]})
    assert {error.reason, error.node} == {:pe_error, {:lifecycle, "OPT"}}
    assert error.details == {:invalid_expiry, %{bad: true}}
  end
end
