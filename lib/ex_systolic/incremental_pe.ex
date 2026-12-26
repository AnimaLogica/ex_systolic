defmodule ExSystolic.IncrementalPE do
  @moduledoc """
  Behaviour for processing elements used by `ExSystolic.Incremental`.

  A clocked `ExSystolic.PE` runs on every tick and treats a missing input
  as `:empty`.  An incremental PE runs only when an input changes, and
  receives the last accepted value of its `:latest` inputs.  The two
  contracts are not interchangeable.

  ## Callbacks

  | Callback | Required | Purpose |
  | --- | --- | --- |
  | `c:init/1` | yes | Returns the initial state |
  | `c:ports/0` or `c:ports/1` | one of them | Declares the ports |
  | `c:update/3` | yes | Calculates the next state and outputs |
  | `c:compare/3` | no | Decides whether a `:latest` output changed |

  ## Port kinds

  | | `:latest` | `:events` |
  | --- | --- | --- |
  | Meaning | A current value, such as a price | Occurrences, such as trades |
  | Input when nothing arrived | The last value, or no key if there is none | `[]` |
  | Output | Any term | A list of events, in order |
  | Unchanged output | Suppressed | Never suppressed |
  | Input required by default | Yes | No |

  Two identical sales must both count.  Send them as events, or send a
  cumulative total on a `:latest` port.

  ## Example

  This PE counts trades and publishes the count.  See the source of
  `ExSystolic.Examples.RunningTotal` for one that uses both port kinds.

      defmodule TradeCount do
        @behaviour ExSystolic.IncrementalPE

        @impl true
        def init(opts), do: Keyword.get(opts, :start, 0)

        @impl true
        def ports do
          [
            %{name: :trades, dir: :in, kind: :events},
            %{name: :count, dir: :out, kind: :latest}
          ]
        end

        @impl true
        def update(count, %{trades: trades}, _context) do
          count = count + length(trades)
          {:ok, count, %{count: count}}
        end
      end

  ## Purity

  Callbacks must be pure, as for `ExSystolic.PE`.  If a callback raises,
  throws, or exits, the epoch is abandoned and the error names the node.
  """

  @typedoc "PE state.  Any term."
  @type state :: term()

  @typedoc "A port name: an atom or `{atom, term}`, such as `{:realized, 3}`."
  @type port_name :: ExSystolic.Space.port_name()

  @typedoc "`:latest` holds a current value.  `:events` holds occurrences."
  @type kind :: :latest | :events

  @typedoc "`:in` for an input port, `:out` for an output port."
  @type dir :: :in | :out

  @typedoc """
  A port declaration.

  - `:name` -- unique within the PE
  - `:dir` -- `:in` or `:out`
  - `:kind` -- `:latest` or `:events`.  An edge must join ports of the
    same kind.
  - `:required` -- for inputs only.  The node waits until every required
    input is ready.  The default is `true` for `:latest` and `false` for
    `:events`.  A required `:events` input is ready only while events are
    pending, so `true` makes the node ignore its other inputs until an
    event arrives.

  Examples:

      %{name: :price, dir: :in, kind: :latest}
      %{name: :trades, dir: :in, kind: :events}
      %{name: :holding, dir: :out, kind: :latest}
  """
  @type port_spec :: %{
          required(:name) => port_name(),
          required(:dir) => dir(),
          required(:kind) => kind(),
          optional(:required) => boolean()
        }

  @typedoc """
  Input values by port name.

  Every `:events` input is present, as a list that may be empty.  A
  `:latest` input is absent until it has a value; this can happen only if
  it is declared with `required: false`.
  """
  @type inputs :: %{port_name() => term()}

  @typedoc """
  Output values by port name.

  Ports may be omitted; an omitted `:latest` port keeps its value.  Only
  declared output ports are allowed.
  """
  @type outputs :: %{port_name() => term()}

  @typedoc """
  Information about the evaluation.

  - `:node` -- ID of the node being evaluated
  - `:epoch` -- number of the current epoch
  """
  @type context :: %{node: term(), epoch: integer()}

  @doc """
  Returns the initial state.

  `opts` are the options from `{module, opts}`, or `[]`.
  """
  @callback init(opts :: keyword()) :: state()

  @doc """
  Returns the port declarations.

  Implement this callback when the ports do not depend on options.
  """
  @callback ports() :: [port_spec()]

  @doc """
  Returns the port declarations for the given options.

  Used instead of `c:ports/0` when both are defined.  It suits a PE with a
  variable number of inputs, such as an aggregation.
  """
  @callback ports(opts :: keyword()) :: [port_spec()]

  @doc """
  Calculates the next state and outputs.

  Returns `{:ok, state, outputs}`, or `{:error, reason}` to abandon the
  epoch.  The new state is kept even when every output is suppressed.
  """
  @callback update(state(), inputs(), context()) ::
              {:ok, state(), outputs()} | {:error, reason :: term()}

  @doc """
  Returns `true` when a `:latest` output has not changed.

  Receives the port name, the previous value, and the new value.  The
  default is `===`.  Define it for values such as decimals, where `1.0`
  and `1.00` are equal but not identical.  Not called for the first value.
  """
  @callback compare(port_name(), old :: term(), new :: term()) :: boolean()

  @optional_callbacks ports: 0, ports: 1, compare: 3

  @doc """
  Returns true when `module` implements the required callbacks.

  ## Examples

      iex> ExSystolic.IncrementalPE.implemented_by?(ExSystolic.Examples.RunningTotal)
      true
      iex> ExSystolic.IncrementalPE.implemented_by?(ExSystolic.PE.MAC)
      false

  """
  @spec implemented_by?(module()) :: boolean()
  def implemented_by?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and
      function_exported?(module, :init, 1) and
      (function_exported?(module, :ports, 0) or function_exported?(module, :ports, 1)) and
      function_exported?(module, :update, 3)
  end

  @doc """
  Compares two `:latest` output values.

  Uses `c:compare/3` when `module` defines it, otherwise `===`.

  ## Examples

      iex> alias ExSystolic.{Examples.RunningTotal, IncrementalPE}
      iex> IncrementalPE.equal?(RunningTotal, :total, 5, 5)
      true
      iex> IncrementalPE.equal?(RunningTotal, :total, 5, 5.0)
      false

  """
  @spec equal?(module(), port_name(), term(), term()) :: boolean()
  def equal?(module, port, old, new) do
    if function_exported?(module, :compare, 3) do
      module.compare(port, old, new)
    else
      old === new
    end
  end

  @doc """
  Looks up a port declaration by name.

  `opts` are passed to `c:ports/1` when the module defines it.

  ## Examples

      iex> alias ExSystolic.{Examples.RunningTotal, IncrementalPE}
      iex> IncrementalPE.fetch_port(RunningTotal, :total)
      {:ok, %{name: :total, dir: :out, kind: :latest}}
      iex> IncrementalPE.fetch_port(RunningTotal, :missing)
      :error

  """
  @spec fetch_port(module(), port_name(), keyword()) :: {:ok, port_spec()} | :error
  def fetch_port(module, name, opts \\ []) do
    case Enum.find(port_list(module, opts), &(&1.name == name)) do
      nil -> :error
      spec -> {:ok, spec}
    end
  end

  @doc """
  Returns the port declarations of a module.

  Uses `c:ports/1` with `opts` when the module defines it, otherwise
  `c:ports/0`.

  ## Examples

      iex> ports = ExSystolic.IncrementalPE.port_list(ExSystolic.Examples.RunningTotal, [])
      iex> Enum.map(ports, & &1.name)
      [:opening, :amounts, :total]

  """
  @spec port_list(module(), keyword()) :: [port_spec()]
  def port_list(module, opts) do
    if function_exported?(module, :ports, 1) do
      module.ports(opts)
    else
      module.ports()
    end
  end
end
