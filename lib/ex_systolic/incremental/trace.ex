defmodule ExSystolic.Incremental.Trace do
  @moduledoc """
  Trace recording for incremental epoch execution.

  Modes:
  - `:disabled` -- no events are stored (default)
  - `:full` -- every evaluation is stored
  - `{:bounded, n}` -- only the last `n` events are retained

  Events are stored in chronological `{epoch, step}` order.
  Durations are observational and excluded from equality helpers.
  """

  defmodule Event do
    @moduledoc """
    One incremental PE evaluation.
    """

    @type t :: %__MODULE__{
            epoch: integer(),
            step: non_neg_integer(),
            node: ExSystolic.Space.coord(),
            input_versions: map(),
            output_versions: map(),
            changed: [ExSystolic.Space.port_name()],
            suppressed: [ExSystolic.Space.port_name()],
            provenance: [{ExSystolic.Space.port_name(), term()}],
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

  @type mode :: :disabled | :full | {:bounded, pos_integer()}

  @type t :: %__MODULE__{
          mode: mode(),
          events: [Event.t()]
        }

  defstruct mode: :disabled, events: []

  @spec new(mode()) :: t()
  def new(mode \\ :disabled), do: %__MODULE__{mode: normalize_mode(mode), events: []}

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
  Logical equality ignoring observational durations.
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
