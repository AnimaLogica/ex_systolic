defmodule ExSystolic.IncrementalPETest do
  use ExUnit.Case, async: true

  alias ExSystolic.IncrementalPE

  defmodule OptionsPE do
    @moduledoc false
    # Declares its ports from options and compares numbers by value.
    @behaviour IncrementalPE
    @impl true
    def init(_opts), do: nil
    @impl true
    def ports(opts), do: for(name <- opts[:inputs], do: %{name: name, dir: :in, kind: :latest})
    @impl true
    def update(state, _inputs, _context), do: {:ok, state, %{}}
    @impl true
    def compare(_port, old, new), do: old == new
  end

  defmodule PlainPE do
    @moduledoc false
    @behaviour IncrementalPE
    @impl true
    def init(_opts), do: nil
    @impl true
    def ports, do: [%{name: :only, dir: :in, kind: :events}]
    @impl true
    def update(state, _inputs, _context), do: {:ok, state, %{}}
  end

  test "implemented_by?/1 accepts ports/0 and ports/1, and rejects a missing module" do
    assert IncrementalPE.implemented_by?(OptionsPE)
    assert IncrementalPE.implemented_by?(PlainPE)
    refute IncrementalPE.implemented_by?(NotAModule)
  end

  test "equal?/4 uses compare/3 when the PE defines it, otherwise ===" do
    assert IncrementalPE.equal?(OptionsPE, :out, 1, 1.0)
    refute IncrementalPE.equal?(PlainPE, :out, 1, 1.0)
    assert IncrementalPE.equal?(PlainPE, :out, 1, 1)
  end

  test "ports are looked up with the options of the PE" do
    assert IncrementalPE.port_list(OptionsPE, inputs: [:x, :y]) == [
             %{name: :x, dir: :in, kind: :latest},
             %{name: :y, dir: :in, kind: :latest}
           ]

    assert IncrementalPE.fetch_port(OptionsPE, :y, inputs: [:x, :y]) ==
             {:ok, %{name: :y, dir: :in, kind: :latest}}

    assert IncrementalPE.fetch_port(OptionsPE, :y, inputs: [:x]) == :error

    assert IncrementalPE.fetch_port(PlainPE, :only) ==
             {:ok, %{name: :only, dir: :in, kind: :events}}
  end
end
