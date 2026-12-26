defmodule ExSystolic.Examples.Finance.Money do
  @moduledoc """
  Decimal helpers for the finance example.

  Amounts are decimals because floats cannot represent most of them
  exactly.
  """

  @doc """
  Converts an integer, string, float or decimal to a decimal.

  ## Examples

      iex> ExSystolic.Examples.Finance.Money.d("12.50")
      Decimal.new("12.50")

  """
  @spec d(term()) :: Decimal.t()
  def d(%Decimal{} = value), do: value
  def d(value) when is_integer(value), do: Decimal.new(value)
  def d(value) when is_binary(value), do: Decimal.new(value)
  def d(value) when is_float(value), do: Decimal.from_float(value)

  @doc "Returns the decimal 0."
  @spec zero() :: Decimal.t()
  def zero, do: Decimal.new(0)

  @doc """
  Returns true if two amounts are equal.

  Decimals are compared by value.  Other terms, such as `:unpriced`, are
  compared with `===`.

  ## Examples

      iex> alias ExSystolic.Examples.Finance.Money
      iex> Money.eq?(Money.d("1.0"), Money.d("1.00"))
      true
      iex> Money.eq?(:unpriced, Money.zero())
      false

  """
  @spec eq?(term(), term()) :: boolean()
  def eq?(%Decimal{} = a, %Decimal{} = b), do: Decimal.equal?(a, b)
  def eq?(a, b), do: a === b

  @doc "Adds two decimals."
  @spec add(Decimal.t(), Decimal.t()) :: Decimal.t()
  def add(a, b), do: Decimal.add(a, b)

  @doc "Subtracts the second decimal from the first."
  @spec sub(Decimal.t(), Decimal.t()) :: Decimal.t()
  def sub(a, b), do: Decimal.sub(a, b)

  @doc "Multiplies two values, converting each with `d/1`."
  @spec mult(term(), term()) :: Decimal.t()
  def mult(a, b), do: Decimal.mult(d(a), d(b))
end
