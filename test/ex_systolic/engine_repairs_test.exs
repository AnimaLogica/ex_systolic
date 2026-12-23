defmodule ExSystolic.EngineRepairsTest do
  use ExUnit.Case, async: true

  alias ExSystolic.{Array, Backend.LinkOps, Backend.Partitioned, Clock, Link, PE.MAC}

  defmodule ForwardPE do
    @behaviour ExSystolic.PE

    @impl true
    def init(_opts), do: nil

    @impl true
    def step(state, inputs, _tick, _context) do
      value =
        cond do
          ExSystolic.PE.present?(Map.get(inputs, :in)) -> Map.get(inputs, :in)
          ExSystolic.PE.present?(Map.get(inputs, :west)) -> Map.get(inputs, :west)
          true -> state
        end

      outputs =
        if ExSystolic.PE.present?(value) do
          %{out: value, east: value}
        else
          %{}
        end

      {value, outputs}
    end
  end

  defmodule NamedPortSpace do
    @behaviour ExSystolic.Space

    @impl true
    def normalize(coord) when coord in [:a, :b], do: {:ok, coord}
    def normalize(_), do: {:error, :invalid}

    @impl true
    def neighbors(:a, _), do: %{out: :b}
    def neighbors(:b, _), do: %{out: nil}

    @impl true
    def ports(_coord, _), do: [:in, :out]

    @impl true
    def coords(_), do: [:a, :b]

    @impl true
    def links(_, _), do: []

    @impl true
    def all_links(_) do
      [
        Link.new({:external, :in}, {:a, :in}),
        Link.new({:a, :out}, {:b, :in})
      ]
    end
  end

  describe "fan-out" do
    test "write_pe_outputs delivers a value to every matching link" do
      links = [
        Link.new({{0, 0}, :east}, {{0, 1}, :west}),
        Link.new({{0, 0}, :east}, {{1, 0}, :north})
      ]

      updated = LinkOps.write_pe_outputs(links, %{{0, 0} => %{east: 11}})

      values =
        Enum.map(updated, fn link ->
          {:ok, val} = link |> Link.tick() |> Link.peek()
          val
        end)

      assert values == [11, 11]
    end
  end

  describe "shared input ports" do
    test "two links into the same destination raise at drain" do
      links = [
        Link.new({{0, 0}, :east}, {{0, 1}, :west}),
        Link.new({{1, 0}, :south}, {{0, 1}, :west})
      ]

      assert_raise ArgumentError, ~r/duplicate destination port/, fn ->
        LinkOps.drain_links(links, [{{0, 1}, :west}])
      end
    end

    test "connect raises when a destination port is already wired" do
      array =
        Array.new(rows: 1, cols: 2)
        |> Array.fill(MAC)
        |> Array.connect(:west_to_east)

      assert_raise ArgumentError, ~r/duplicate destination port/, fn ->
        Array.connect(array, :west_to_east)
      end
    end
  end

  describe "latency" do
    test "internal latency-2 delays delivery by two ticks" do
      array =
        Array.new(rows: 1, cols: 2)
        |> Array.fill(ForwardPE)
        |> then(fn array ->
          links = [
            Link.new({{-1, 0}, :east}, {{0, 0}, :west}),
            Link.new({{0, 0}, :east}, {{0, 1}, :west}, latency: 2),
            Link.new({{-1, 1}, :south}, {{0, 0}, :north}),
            Link.new({{-1, 2}, :south}, {{0, 1}, :north})
          ]

          %{array | links: links}
        end)
        |> Array.input(:west, [{{0, 0}, [7]}])

      after_one = Clock.step(array)
      {_mod, s00} = after_one.pes[{0, 0}]
      {_mod, s01} = after_one.pes[{0, 1}]
      assert s00 == 7
      assert s01 == nil

      after_two = Clock.step(after_one)
      {_mod, s01_t2} = after_two.pes[{0, 1}]
      assert s01_t2 == nil

      after_three = Clock.step(after_two)
      {_mod, s01_t3} = after_three.pes[{0, 1}]
      assert s01_t3 == 7
    end

    test "boundary latency-2 is readable at tick T+1" do
      array =
        Array.new(rows: 1, cols: 1)
        |> Array.fill(ForwardPE)
        |> then(fn array ->
          %{array | links: [Link.new({{-1, 0}, :east}, {{0, 0}, :west}, latency: 2)]}
        end)
        |> Array.input(:west, [{{0, 0}, [4]}])

      after_one = Clock.step(array)
      {_mod, s1} = after_one.pes[{0, 0}]
      assert s1 == nil

      after_two = Clock.step(after_one)
      {_mod, s2} = after_two.pes[{0, 0}]
      assert s2 == 4
    end
  end

  describe "space-driven construction" do
    test "custom space does not require rows and cols" do
      array = Array.new(space: {NamedPortSpace, []}) |> Array.fill(ForwardPE)
      assert array.grid == nil
      assert Map.keys(array.pes) |> Enum.sort() == [:a, :b]
    end

    test "materialize_links uses all_links and non-compass ports" do
      array =
        Array.new(space: {NamedPortSpace, []})
        |> Array.fill(ForwardPE)
        |> Array.materialize_links()

      assert length(array.links) == 2
      assert Enum.any?(array.links, &(&1.to == {:b, :in}))
    end

    test "put_pe assigns a different module to one node" do
      array =
        Array.new(rows: 1, cols: 2)
        |> Array.put_pe({0, 0}, MAC, acc: 3)
        |> Array.put_pe({0, 1}, ForwardPE)

      assert array.pes[{0, 0}] == {MAC, 3}
      assert array.pes[{0, 1}] == {ForwardPE, nil}
    end
  end

  describe "partitioned guard" do
    test "partitioned backend raises for non-Grid2D spaces" do
      array =
        Array.new(space: {NamedPortSpace, []})
        |> Array.fill(ForwardPE)
        |> Array.materialize_links()

      assert_raise ArgumentError, ~r/requires ExSystolic.Space.Grid2D/, fn ->
        Partitioned.run(array, ticks: 1)
      end
    end
  end

  describe "unmatched input" do
    test "Clock.step raises for a stream with no matching link" do
      array =
        Array.new(rows: 1, cols: 1)
        |> Array.fill(MAC)
        |> Array.input(:west, [{{0, 0}, [1]}])

      assert_raise ArgumentError, ~r/no matching link/, fn ->
        Clock.step(array)
      end
    end
  end

  describe "trace order" do
    test "interpreted and partitioned store identical traces without extra sorting" do
      array =
        Array.new(rows: 6, cols: 6)
        |> Array.fill(MAC)
        |> Array.connect(:west_to_east)
        |> Array.connect(:north_to_south)
        |> Array.trace(true)

      interp = Clock.run(array, ticks: 2, backend: :interpreted)
      part = Clock.run(array, ticks: 2, backend: :partitioned, tile_rows: 2, tile_cols: 2)

      assert Enum.map(interp.trace.events, &{&1.tick, &1.coord}) ==
               Enum.map(part.trace.events, &{&1.tick, &1.coord})
    end
  end

  describe "scaling smoke" do
    # Work is measured in reductions, not time, so the host does not matter.
    test "the cost of a tick grows with the number of nodes, not its square" do
      [small, large] = for n <- [250, 2_000], do: tick_reductions(n)
      assert large < small * 16
    end
  end

  defp tick_reductions(n) do
    array =
      Array.new(rows: 1, cols: n)
      |> Array.fill(ForwardPE)
      |> Array.connect(:west_to_east)
      |> Array.input(:west, [{{0, 0}, [1]}])

    {:reductions, before} = Process.info(self(), :reductions)
    result = Clock.step(array)
    {:reductions, later} = Process.info(self(), :reductions)

    assert result.pes[{0, 0}] == {ForwardPE, 1}
    later - before
  end
end
