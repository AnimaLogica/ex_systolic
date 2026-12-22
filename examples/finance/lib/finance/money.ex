defmodule ExSystolic.Examples.Finance.Money do
  @moduledoc """
  Decimal helpers for the finance example.
  """

  @spec d(term()) :: Decimal.t()
  def d(%Decimal{} = value), do: value
  def d(value) when is_integer(value), do: Decimal.new(value)
  def d(value) when is_binary(value), do: Decimal.new(value)
  def d(value) when is_float(value), do: Decimal.from_float(value)

  @spec zero() :: Decimal.t()
  def zero, do: Decimal.new(0)

  @spec eq?(term(), term()) :: boolean()
  def eq?(%Decimal{} = a, %Decimal{} = b), do: Decimal.equal?(a, b)
  def eq?(a, b), do: a === b

  @spec add(Decimal.t(), Decimal.t()) :: Decimal.t()
  def add(a, b), do: Decimal.add(a, b)

  @spec sub(Decimal.t(), Decimal.t()) :: Decimal.t()
  def sub(a, b), do: Decimal.sub(a, b)

  @spec mult(term(), term()) :: Decimal.t()
  def mult(a, b), do: Decimal.mult(d(a), d(b))
end
