defmodule ExSystolic.Incremental.Error do
  @moduledoc """
  A structured error from `ExSystolic.Incremental`.

  Functions return this struct in `{:error, error}`.  It is also an
  exception, so it can be raised.

  ## Reasons from `Incremental.new/3`

  | `:reason` | `:node` | `:details` |
  | --- | --- | --- |
  | `:invalid_graph` | `nil` | List of `t:ExSystolic.Space.Graph.error/0` |
  | `:invalid_latency` | `nil` | List of `{from, to, latency}`.  Every edge must have latency 1. |
  | `:missing_pe` | `nil` | List of `{:missing_pe, node}` |
  | `:unknown_node` | `nil` | List of nodes that have a PE but are not in the graph |
  | `:invalid_pe` | node | The value that is not a module or `{module, opts}`, or the module that does not implement `ExSystolic.IncrementalPE` |
  | `:invalid_port_spec` | node | The invalid declaration, or `{:duplicate_names, names}` |
  | `:invalid_port` | node | A port used by an edge or external input that the PE does not declare in that direction |
  | `:port_kind_mismatch` | `nil` | `{from, to, from_kind, to_kind}` |
  | `:unconnected_port` | `nil` | List of `{node, port}`: required inputs with no edge or external input |
  | `:pe_error` | node | A failure in `ports/0`, `ports/1` or `init/1`.  See below. |

  ## Reasons from `Incremental.run_epoch/2`

  | `:reason` | `:node` | `:details` |
  | --- | --- | --- |
  | `:invalid_epoch` | `nil` | The epoch, which is not an integer |
  | `:stale_epoch` | `nil` | `{epoch, last_committed_epoch}` |
  | `:invalid_batch` | `nil` | `:missing_updates`, `{:unknown_keys, keys}`, or `{:updates_not_a_list, value}` |
  | `:invalid_input` | node or `nil` | `{:missing, :value}`, `{:revision, value}`, `{:seq, value}`, or an update with no valid `:type` |
  | `:unknown_node` | `nil` | The node ID |
  | `:invalid_port` | node | A port that is not an external input of the kind the update needs |
  | `:event_gap` | node | `{port, last_accepted_seq, received_seq}` |
  | `:invalid_output` | node | `{:undeclared_ports, ports}`, or `{:not_a_list, port, value}` for an `:events` output |
  | `:pe_error` | node | A failure in `update/3` or `compare/3`.  See below. |

  `Incremental.node_state/2` and `Incremental.node_outputs/2` return
  `:unknown_node`.

  ## Details of `:pe_error`

  - The reason from the PE, when `update/3` returns `{:error, reason}`
  - `{:callback_failed, callback, kind, value, stacktrace}`, when a
    callback raises, throws, or exits.  `callback` is `:init`, `:ports`,
    `:update` or `:compare`.  `kind` is `:error`, `:throw` or `:exit`.
  - `{:invalid_return, callback, value}`, when `update/3` or `compare/3`
    returns an unsupported value
  """

  @typedoc """
  - `:reason` -- the kind of error, from the tables in the module
    documentation
  - `:node` -- the node that caused the error, or `nil`
  - `:details` -- a term that depends on `:reason`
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

  @doc """
  Builds an error.

  ## Options

  - `:node` -- the node that caused the error (default `nil`)
  - `:details` -- any term (default `nil`)

  ## Examples

      iex> error = ExSystolic.Incremental.Error.new(:event_gap, node: :account, details: {:amounts, 2, 4})
      iex> Exception.message(error)
      "incremental error :event_gap at :account: {:amounts, 2, 4}"
      iex> ExSystolic.Incremental.Error.new(:stale_epoch).node
      nil

  """
  @spec new(atom(), keyword()) :: t()
  def new(reason, opts \\ []) do
    %__MODULE__{
      reason: reason,
      node: Keyword.get(opts, :node),
      details: Keyword.get(opts, :details)
    }
  end
end
