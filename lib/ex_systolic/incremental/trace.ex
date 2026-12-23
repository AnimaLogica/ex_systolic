defmodule ExSystolic.Incremental.Trace do
  @moduledoc """
  A record of node evaluations in an incremental engine.

  Select a mode with the `:trace` option of
  `ExSystolic.Incremental.new/3`, then read `engine.trace.events`.
  Events are in evaluation order: by epoch, then by step.

  ## Examples

      iex> alias ExSystolic.{Examples.RunningTotal, Incremental, Space.Graph}
      iex> graph = Graph.new() |> Graph.add_node(:account) |> Graph.add_input(:account, :opening)
      iex> {:ok, engine} = Incremental.new(graph, %{account: RunningTotal}, trace: :full)
      iex> update = %{type: :latest, node: :account, port: :opening, revision: 3, value: 100}
      iex> {:ok, engine, _report} = Incremental.run_epoch(engine, %{epoch: 1, updates: [update]})
      iex> [event] = engine.trace.events
      iex> {event.node, event.provenance, event.changed, event.output_versions}
      {:account, [opening: 3], [:total], %{total: 1}}

  """

  defmodule Event do
    @moduledoc """
    One evaluation of one node.
    """

    @typedoc """
    - `:epoch` -- the epoch number
    - `:step` -- position of the node in topological order, from 0
    - `:node` -- the node ID
    - `:input_versions` -- version of every input that has received data:
      the revision or sequence number of an external input, or the output
      version of the upstream port
    - `:output_versions` -- version of every output that has been written.
      A version starts at 1 and rises when a `:latest` value changes or an
      `:events` port emits at least one event.
    - `:changed` -- `:latest` outputs that changed, in declaration order
    - `:suppressed` -- `:latest` outputs that did not change, in
      declaration order
    - `:provenance` -- the inputs that caused this evaluation, as
      `{port, version}` in declaration order
    - `:state_before`, `:state_after` -- PE state around the evaluation
    - `:duration_us` -- time spent in `update/3`, in microseconds.  It
      varies between runs; see `ExSystolic.Incremental.Trace.logical_events/1`.
    """
    @type t :: %__MODULE__{
            epoch: integer(),
            step: non_neg_integer(),
            node: ExSystolic.Space.coord(),
            input_versions: map(),
            output_versions: map(),
            changed: [ExSystolic.Space.port_name()],
            suppressed: [ExSystolic.Space.port_name()],
            provenance: [{ExSystolic.Space.port_name(), pos_integer()}],
            state_before: term(),
            state_after: term(),
            duration_us: non_neg_integer() | nil
          }

    @enforce_keys [
      :epoch,
      :step,
      :node,
      :input_versions,
      :output_versions,
      :changed,
      :suppressed,
      :provenance,
      :state_before,
      :state_after
    ]
    defstruct [
      :epoch,
      :step,
      :node,
      :input_versions,
      :output_versions,
      :changed,
      :suppressed,
      :provenance,
      :state_before,
      :state_after,
      duration_us: nil
    ]
  end

  @typedoc """
  - `:disabled` -- store nothing (default)
  - `:full` -- store every evaluation.  Memory grows with each epoch.
  - `{:bounded, n}` -- store the last `n` evaluations
  """
  @type mode :: :disabled | :full | {:bounded, pos_integer()}

  @typedoc """
  - `:mode` -- the recording mode
  - `:events` -- recorded evaluations, oldest first
  """
  @type t :: %__MODULE__{
          mode: mode(),
          events: [Event.t()]
        }

  defstruct mode: :disabled, events: []

  @doc """
  Returns an empty trace.

  Raises `ArgumentError` for an unknown mode.

  ## Examples

      iex> ExSystolic.Incremental.Trace.new({:bounded, 10})
      %ExSystolic.Incremental.Trace{mode: {:bounded, 10}, events: []}
      iex> ExSystolic.Incremental.Trace.new({:bounded, 0})
      ** (ArgumentError) unknown trace mode {:bounded, 0}

  """
  @spec new(mode()) :: t()
  def new(mode \\ :disabled), do: %__MODULE__{mode: normalize_mode(mode), events: []}

  @doc """
  Adds an event, following the trace mode.

  The engine calls this function.  Applications only read the trace.

  ## Examples

      iex> alias ExSystolic.Incremental.Trace
      iex> event = %Trace.Event{
      ...>   epoch: 1,
      ...>   step: 0,
      ...>   node: :account,
      ...>   input_versions: %{opening: 1},
      ...>   output_versions: %{total: 1},
      ...>   changed: [:total],
      ...>   suppressed: [],
      ...>   provenance: [opening: 1],
      ...>   state_before: 0,
      ...>   state_after: 0
      ...> }
      iex> trace = Trace.new({:bounded, 1}) |> Trace.record(event) |> Trace.record(%{event | epoch: 2})
      iex> Enum.map(trace.events, & &1.epoch)
      [2]
      iex> Trace.record(Trace.new(:disabled), event).events
      []

  """
  @spec record(t(), Event.t()) :: t()
  def record(%__MODULE__{mode: :disabled} = trace, _event), do: trace

  def record(%__MODULE__{mode: :full, events: events} = trace, event) do
    %{trace | events: events ++ [event]}
  end

  def record(%__MODULE__{mode: {:bounded, n}, events: events} = trace, event) do
    next = events ++ [event]
    trimmed = if length(next) > n, do: Enum.take(next, -n), else: next
    %{trace | events: trimmed}
  end

  @doc """
  Returns the events as maps without `:duration_us`.

  Use it to compare two runs, because durations differ between runs.

  ## Examples

      iex> alias ExSystolic.Incremental.Trace
      iex> Trace.logical_events(Trace.new(:full))
      []

  """
  @spec logical_events(t()) :: [map()]
  def logical_events(%__MODULE__{events: events}) do
    Enum.map(events, fn event ->
      event
      |> Map.from_struct()
      |> Map.delete(:duration_us)
    end)
  end

  defp normalize_mode(:disabled), do: :disabled
  defp normalize_mode(:full), do: :full
  defp normalize_mode({:bounded, n}) when is_integer(n) and n > 0, do: {:bounded, n}

  defp normalize_mode(other) do
    raise ArgumentError, "unknown trace mode #{inspect(other)}"
  end
end
