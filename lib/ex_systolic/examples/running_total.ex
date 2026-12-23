defmodule ExSystolic.Examples.RunningTotal do
  @moduledoc """
  An incremental PE that adds amounts to an opening balance.

  It is a small, complete implementation of `ExSystolic.IncrementalPE`
  that uses both port kinds.

  ## Ports

  | Port | Direction | Kind | Required | Meaning |
  | --- | --- | --- | --- | --- |
  | `:opening` | in | `:latest` | yes | Current opening balance |
  | `:amounts` | in | `:events` | no | Amounts to add, each counted once |
  | `:total` | out | `:latest` | -- | Opening balance plus all amounts |

  `:amounts` is optional so that a new opening balance updates the total
  even when no amount has arrived.

  The state is the sum of the amounts received so far.

  ## Examples

      iex> alias ExSystolic.Examples.RunningTotal
      iex> state = RunningTotal.init([])
      iex> RunningTotal.update(state, %{opening: 100, amounts: [5, 10]}, %{})
      {:ok, 15, %{total: 115}}
      iex> RunningTotal.update(15, %{opening: 200, amounts: []}, %{})
      {:ok, 15, %{total: 215}}
      iex> RunningTotal.update(15, %{opening: 200, amounts: [:ten]}, %{})
      {:error, {:invalid_amount, :ten}}

  """

  @behaviour ExSystolic.IncrementalPE

  @doc "Returns the initial sum, 0.  Options are ignored."
  @impl true
  @spec init(keyword()) :: number()
  def init(_opts), do: 0

  @doc "Returns the port declarations."
  @impl true
  def ports do
    [
      %{name: :opening, dir: :in, kind: :latest},
      %{name: :amounts, dir: :in, kind: :events, required: false},
      %{name: :total, dir: :out, kind: :latest}
    ]
  end

  @doc """
  Adds the new amounts and returns the total.

  Returns `{:error, {:invalid_amount, value}}` for the first amount that
  is not a number.
  """
  @impl true
  def update(sum, %{opening: opening, amounts: amounts}, _context) do
    case Enum.find(amounts, :none, &(not is_number(&1))) do
      :none ->
        sum = sum + Enum.sum(amounts)
        {:ok, sum, %{total: opening + sum}}

      invalid ->
        {:error, {:invalid_amount, invalid}}
    end
  end
end
