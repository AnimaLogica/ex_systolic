defmodule ExSystolic.TraceTest do
  use ExUnit.Case, async: true

  alias ExSystolic.Trace
  alias ExSystolic.Trace.Event

  doctest Trace

  describe "new/1" do
    test "creates empty trace" do
      trace = Trace.new()
      assert trace.events == []
    end

    test "creates trace with initial events" do
      event = %Event{
        tick: 0,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      trace = Trace.new([event])
      assert length(trace.events) == 1
    end
  end

  describe "record/2" do
    test "appends event to trace" do
      trace = Trace.new()

      event = %Event{
        tick: 0,
        coord: {0, 0},
        inputs: %{west: 3},
        outputs: %{result: 12},
        state_before: 0,
        state_after: 12
      }

      trace2 = Trace.record(trace, event)
      assert length(trace2.events) == 1
      assert hd(trace2.events).tick == 0
    end

    test "events are ordered by recording order" do
      trace = Trace.new()

      e0 = %Event{
        tick: 0,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      e1 = %Event{
        tick: 1,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      trace2 = trace |> Trace.record(e0) |> Trace.record(e1)

      # Trace stores events in reverse-chronological order for
      # efficient appends, so reverse before asserting the logical
      # sequence.
      assert [0, 1] = trace2.events |> Enum.reverse() |> Enum.map(& &1.tick)
    end
  end

  describe "limit/2" do
    defp numbered(ticks) do
      for tick <- ticks do
        %Event{
          tick: tick,
          coord: {0, 0},
          inputs: %{},
          outputs: %{},
          state_before: 0,
          state_after: 0
        }
      end
    end

    defp ticks(trace), do: Enum.map(trace.events, & &1.tick)

    test "record/2 and record_all/2 keep the same newest events" do
      for limit <- 1..6 do
        trace = Trace.limit(Trace.new(), limit)
        one_by_one = Enum.reduce(numbered(0..4), trace, &Trace.record(&2, &1))

        assert ticks(one_by_one) == Enum.take([4, 3, 2, 1, 0], limit)
        assert one_by_one == Trace.record_all(trace, numbered(0..4))

        assert one_by_one ==
                 trace |> Trace.record_all(numbered(0..2)) |> Trace.record_all(numbered(3..4))
      end
    end

    test "a limit drops older events that were already recorded" do
      trace = Trace.new() |> Trace.record_all(numbered(0..4)) |> Trace.limit(2)
      assert ticks(trace) == [4, 3]

      assert trace |> Trace.limit(:infinity) |> Trace.record_all(numbered(5..6)) |> ticks() == [
               6,
               5,
               4,
               3
             ]
    end

    test "queries return the kept events, oldest first" do
      trace = Trace.new() |> Trace.limit(3) |> Trace.record_all(numbered(0..4))
      assert trace |> Trace.for_coord({0, 0}) |> Enum.map(& &1.tick) == [2, 3, 4]
      assert Trace.at(trace, 1) == []
    end
  end

  describe "at/2" do
    test "filters by tick" do
      e0 = %Event{
        tick: 0,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      e1 = %Event{
        tick: 1,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      e2 = %Event{
        tick: 1,
        coord: {1, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      trace = Trace.new([e0, e1, e2])
      assert [_e0] = Trace.at(trace, 0)
      assert [_e0, _e1] = Trace.at(trace, 1)
      assert [] = Trace.at(trace, 5)
    end

    test "for_coord returns events in chronological order when using record" do
      e0 = %Event{
        tick: 0,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      e1 = %Event{
        tick: 1,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 1
      }

      e2 = %Event{
        tick: 2,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 2
      }

      trace = Trace.new() |> Trace.record(e0) |> Trace.record(e1) |> Trace.record(e2)

      assert [0] = Trace.at(trace, 0) |> Enum.map(& &1.tick)
      assert [1] = Trace.at(trace, 1) |> Enum.map(& &1.tick)
      assert [2] = Trace.at(trace, 2) |> Enum.map(& &1.tick)

      for_coord = Trace.for_coord(trace, {0, 0}) |> Enum.map(& &1.tick)
      assert for_coord == [0, 1, 2]
    end
  end

  describe "for_coord/2" do
    test "filters by coordinate" do
      e0 = %Event{
        tick: 0,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      e1 = %Event{
        tick: 1,
        coord: {0, 0},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      e2 = %Event{
        tick: 0,
        coord: {1, 1},
        inputs: %{},
        outputs: %{},
        state_before: 0,
        state_after: 0
      }

      trace = Trace.new([e0, e1, e2])
      assert length(Trace.for_coord(trace, {0, 0})) == 2
      assert length(Trace.for_coord(trace, {1, 1})) == 1
    end
  end
end
