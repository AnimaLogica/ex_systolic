defmodule ExSystolic.IncrementalPE do
  @moduledoc """
  Behaviour for processing elements used in incremental graph epochs.

  Clocked `ExSystolic.PE` modules treat a missing input as `:empty`.
  Incremental PEs receive the last accepted `:latest` value and the
  events delivered for this evaluation.  The engine rejects modules
  that do not implement this behaviour.

  ## Callbacks

  - `init/1` -- initial state
  - `ports/0` -- declared ports
  - `update/3` -- pure transition
  - `compare/3` -- optional equality for a `:latest` output; default `===`

  ## Port declarations

      %{name: :price, dir: :in, kind: :latest, required: false}
      %{name: :trades, dir: :in, kind: :events, required: true}
      %{name: :holding, dir: :out, kind: :latest}

  ## Purity

  Callbacks must be pure, as for `ExSystolic.PE`.
  """

  @type state :: term()
  @type port_name :: ExSystolic.Space.port_name()
  @type kind :: :latest | :events
  @type dir :: :in | :out

  @type port_spec :: %{
          required(:name) => port_name(),
          required(:dir) => dir(),
          required(:kind) => kind(),
          optional(:required) => boolean()
        }

  @type inputs :: %{port_name() => term()}
  @type outputs :: %{port_name() => term()}
  @type context :: %{optional(atom()) => term()}

  @callback init(opts :: keyword()) :: state()
  @callback ports() :: [port_spec()]
  @callback ports(opts :: keyword()) :: [port_spec()]
  @callback update(state(), inputs(), context()) ::
              {:ok, state(), outputs()} | {:error, term()}
  @callback compare(port_name(), term(), term()) :: boolean()

  @optional_callbacks ports: 0, ports: 1, compare: 3

  @doc """
  Returns true when `module` implements the incremental PE callbacks.
  """
  @spec implemented_by?(module()) :: boolean()
  def implemented_by?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and
      function_exported?(module, :init, 1) and
      (function_exported?(module, :ports, 0) or function_exported?(module, :ports, 1)) and
      function_exported?(module, :update, 3)
  end

  @doc """
  Compares two `:latest` output values using the module callback or `===`.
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
  """
  @spec fetch_port(module(), port_name()) :: {:ok, port_spec()} | :error
  def fetch_port(module, name) do
    fetch_port(module, name, [])
  end

  @spec fetch_port(module(), port_name(), keyword()) :: {:ok, port_spec()} | :error
  def fetch_port(module, name, opts) do
    case Enum.find(port_list(module, opts), &(&1.name == name)) do
      nil -> :error
      spec -> {:ok, spec}
    end
  end

  @doc """
  Returns the port list for a module, preferring `ports/1` when present.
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
