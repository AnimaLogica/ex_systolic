defmodule ExSystolic.Incremental.Error do
  @moduledoc """
  Structured error returned by incremental epoch execution.
  """

  @type t :: %__MODULE__{
          reason: atom(),
          node: ExSystolic.Space.coord() | nil,
          details: term()
        }

  defexception [:reason, :node, :details]

  @impl true
  def message(%__MODULE__{reason: reason, node: nil, details: details}) do
    "incremental error #{inspect(reason)}: #{inspect(details)}"
  end

  def message(%__MODULE__{reason: reason, node: node, details: details}) do
    "incremental error #{inspect(reason)} at #{inspect(node)}: #{inspect(details)}"
  end

  @spec new(atom(), keyword()) :: t()
  def new(reason, opts \\ []) do
    %__MODULE__{
      reason: reason,
      node: Keyword.get(opts, :node),
      details: Keyword.get(opts, :details)
    }
  end
end
