defmodule ExSystolic.Incremental do
  @moduledoc """
  Deterministic incremental evaluation of a directed acyclic graph.

  An *epoch* is one input batch and the coherent result it produces.
  Only nodes affected by the batch are evaluated.  Each node runs at
  most once per epoch, in topological order, after its affected upstream
  nodes, so no node sees a mix of old and new values.

  Nodes implement `ExSystolic.IncrementalPE`.  Clocked `ExSystolic.PE`
  modules are rejected.

  ## Example

  `ExSystolic.Examples.RunningTotal` adds amounts to an opening balance.
  Here, the total of `:account` is the opening balance of `:group`.

      iex> alias ExSystolic.{Examples.RunningTotal, Incremental, Space.Graph}
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:account)
      ...>   |> Graph.add_node(:group)
      ...>   |> Graph.add_input(:account, :opening)
      ...>   |> Graph.add_input(:account, :amounts)
      ...>   |> Graph.connect({:account, :total}, {:group, :opening})
      iex> {:ok, engine} = Incremental.new(graph, %{account: RunningTotal, group: RunningTotal})
      iex> batch = %{
      ...>   epoch: 1,
      ...>   updates: [
      ...>     %{type: :latest, node: :account, port: :opening, revision: 1, value: 100},
      ...>     %{type: :event, node: :account, port: :amounts, seq: 1, value: 25}
      ...>   ]
      ...> }
      iex> {:ok, engine, report} = Incremental.run_epoch(engine, batch)
      iex> report.evaluated
      [:account, :group]
      iex> Incremental.node_outputs(engine, :group)
      {:ok, %{total: 125}}

  ## Evaluation rules

  - A node is evaluated when one of its inputs changed or received an
    event, and every required input is ready.
  - A required `:latest` input is ready once it has a value.  A required
    `:events` input is ready only while events are pending.  `:latest`
    inputs are required by default and `:events` inputs are not.
  - A node that is not ready is reported as waiting.  It keeps its
    values and pending events for a later epoch.
  - An unchanged `:latest` output is suppressed and does not affect
    downstream nodes.  `:events` outputs are never suppressed.
  - A node with no inputs is never evaluated.

  ## Errors

  Any error abandons the whole epoch.  The engine passed to
  `run_epoch/2` is unchanged and can be used again.  See
  `ExSystolic.Incremental.Error` for every reason.

  ## Corrections and checkpoints

  An engine is an immutable value, so a checkpoint is an engine the
  application kept.  To correct an event, replay the corrected sequence
  from a clean engine or an earlier checkpoint.  Reusing a sequence
  number with a different payload cannot be detected; it is ignored as a
  duplicate.

  ## Telemetry

  Each committed epoch emits `[:ex_systolic, :incremental, :epoch]`.
  Failed epochs emit nothing.

  - Measurements: `:duration` in native time units (convert with
    `System.convert_time_unit/3`), `:evaluated`, and `:skipped`
  - Metadata: `:epoch`
  """

  alias ExSystolic.Incremental.Error
  alias ExSystolic.Incremental.Trace
  alias ExSystolic.IncrementalPE
  alias ExSystolic.Space.Graph

  @typedoc "A node ID from the graph.  Any term."
  @type node_id :: Graph.node_id()

  @typedoc """
  A PE assignment: a module, or a module with options for `init/1` and
  `ports/1`.
  """
  @type pe :: module() | {module(), keyword()}

  @typedoc """
  A new value for an external `:latest` input.

  - `:node`, `:port` -- an external input declared with `Graph.add_input/3`
  - `:revision` -- positive integer.  A revision at or below the last
    accepted one is ignored.  Gaps are allowed.
  - `:value` -- any term, including `nil`

  If a batch updates one port several times, the last accepted value is
  used.
  """
  @type latest_update :: %{
          type: :latest,
          node: node_id(),
          port: ExSystolic.Space.port_name(),
          revision: pos_integer(),
          value: term()
        }

  @typedoc """
  One occurrence for an external `:events` input.

  - `:node`, `:port` -- an external input declared with `Graph.add_input/3`
  - `:seq` -- sequence number, starting at 1 and contiguous for each
    port.  A number at or below the last accepted one is ignored.  A gap
    rejects the batch.
  - `:value` -- any term, including `nil`
  """
  @type event_update :: %{
          type: :event,
          node: node_id(),
          port: ExSystolic.Space.port_name(),
          seq: pos_integer(),
          value: term()
        }

  @typedoc """
  The input of `run_epoch/2`.  Both keys are required.

  - `:epoch` -- integer greater than the last committed epoch
  - `:updates` -- updates, applied in list order.  May be empty.
  """
  @type batch :: %{epoch: integer(), updates: [latest_update() | event_update()]}

  @typedoc """
  An update that was ignored because it was already applied.

  `:reason` is `:stale` with `:revision`, or `:duplicate` with `:seq`.
  """
  @type ignored ::
          %{
            reason: :stale,
            node: node_id(),
            port: ExSystolic.Space.port_name(),
            revision: pos_integer()
          }
          | %{
              reason: :duplicate,
              node: node_id(),
              port: ExSystolic.Space.port_name(),
              seq: pos_integer()
            }

  @typedoc """
  The result of a committed epoch.

  - `:epoch` -- the committed epoch
  - `:evaluated` -- evaluated nodes, in evaluation order
  - `:waiting` -- nodes affected in this epoch that are not ready.  Nodes
    left waiting by an earlier epoch are not repeated.
  - `:suppressed` -- unchanged `:latest` outputs, in evaluation order and
    then port declaration order
  - `:ignored` -- ignored updates, in batch order
  - `:skipped` -- number of nodes that did not need evaluation.  Every
    node is evaluated, waiting, or skipped.
  """
  @type report :: %{
          epoch: integer(),
          evaluated: [node_id()],
          waiting: [node_id()],
          suppressed: [{node_id(), ExSystolic.Space.port_name()}],
          ignored: [ignored()],
          skipped: non_neg_integer()
        }

  @typedoc """
  An incremental engine.

  - `:graph` -- the validated graph
  - `:nodes` -- internal state of each node.  Use `node_state/2` and
    `node_outputs/2` to read it.
  - `:order` -- node IDs in topological order
  - `:index` -- position of each node in `:order`
  - `:out_edges` -- outgoing edges of each node that has any
  - `:epoch` -- last committed epoch, or `nil` before the first
  - `:trace` -- recorded evaluations
  """
  @type t :: %__MODULE__{
          graph: Graph.t(),
          nodes: map(),
          order: [node_id()],
          index: %{node_id() => non_neg_integer()},
          out_edges: %{node_id() => [Graph.edge()]},
          epoch: integer() | nil,
          trace: Trace.t()
        }

  defstruct [:graph, :nodes, :order, :index, :out_edges, :epoch, :trace]

  @batch_keys [:epoch, :updates]

  @doc """
  Builds an engine from a graph and its PEs.

  ## Arguments

  - `graph` -- an `ExSystolic.Space.Graph`.  Every edge must have
    latency 1.
  - `pes` -- a map with one `module` or `{module, opts}` for every node

  ## Options

  - `:trace` -- `:disabled` (default), `:full`, or `{:bounded, n}` to keep
    the last `n` evaluations.  Any other value raises `ArgumentError`.

  ## Returns

  - `{:ok, engine}`
  - `{:error, error}` -- the graph, a PE, or a port declaration is
    invalid.  See `ExSystolic.Incremental.Error`.

  ## Examples

      iex> alias ExSystolic.{Examples.RunningTotal, Incremental, Space.Graph}
      iex> graph = Graph.new() |> Graph.add_node(:account) |> Graph.add_input(:account, :opening)
      iex> {:ok, engine} = Incremental.new(graph, %{account: RunningTotal}, trace: {:bounded, 100})
      iex> {engine.epoch, engine.order}
      {nil, [:account]}

  A required input must be connected:

      iex> alias ExSystolic.{Examples.RunningTotal, Incremental, Space.Graph}
      iex> graph = Graph.new() |> Graph.add_node(:account)
      iex> {:error, error} = Incremental.new(graph, %{account: RunningTotal})
      iex> {error.reason, error.details}
      {:unconnected_port, [{:account, :opening}]}

  Clocked PEs are rejected:

      iex> alias ExSystolic.{Incremental, PE.MAC, Space.Graph}
      iex> {:error, error} = Incremental.new(Graph.add_node(Graph.new(), :mac), %{mac: MAC})
      iex> {error.reason, error.node}
      {:invalid_pe, :mac}

  """
  @spec new(Graph.t(), %{node_id() => pe()}, keyword()) :: {:ok, t()} | {:error, Error.t()}
  def new(%Graph{} = graph, pes, opts \\ []) when is_map(pes) do
    trace = Trace.new(Keyword.get(opts, :trace, :disabled))

    with :ok <- validate_graph(graph),
         :ok <- validate_latency(graph),
         :ok <- validate_pe_nodes(graph, pes),
         {:ok, nodes} <- init_nodes(graph, pes),
         :ok <- validate_edge_ports(graph, nodes),
         :ok <- validate_external_ports(graph, nodes),
         :ok <- validate_connected(graph, nodes) do
      order = Graph.topological_order(graph)

      {:ok,
       %__MODULE__{
         graph: graph,
         nodes: nodes,
         order: order,
         index: order |> Enum.with_index() |> Map.new(),
         out_edges: Enum.group_by(Graph.edges(graph), &elem(&1.from, 0)),
         epoch: nil,
         trace: trace
       }}
    end
  end

  @doc """
  Applies one batch and runs the epoch to completion.

  ## Arguments

  - `engine` -- an engine from `new/3` or an earlier epoch
  - `batch` -- see `t:batch/0`

  ## Returns

  - `{:ok, engine, report}` -- the committed engine and a `t:report/0`
  - `{:error, error}` -- the epoch was abandoned.  `engine` is still
    usable, and neither the epoch number nor any revision or sequence
    number has been consumed.

  ## Examples

      iex> alias ExSystolic.{Examples.RunningTotal, Incremental, Space.Graph}
      iex> graph =
      ...>   Graph.new()
      ...>   |> Graph.add_node(:account)
      ...>   |> Graph.add_input(:account, :opening)
      ...>   |> Graph.add_input(:account, :amounts)
      iex> {:ok, engine} = Incremental.new(graph, %{account: RunningTotal})
      iex> opening = &%{type: :latest, node: :account, port: :opening, revision: &1, value: &2}
      iex> amount = &%{type: :event, node: :account, port: :amounts, seq: &1, value: &2}
      iex> # A required input has no value, so the node waits and keeps the event.
      iex> {:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 1, updates: [amount.(1, 5)]})
      iex> {report.evaluated, report.waiting}
      {[], [:account]}
      iex> # The missing value arrives.
      iex> {:ok, engine, _} = Incremental.run_epoch(engine, %{epoch: 2, updates: [opening.(1, 100)]})
      iex> Incremental.node_outputs(engine, :account)
      {:ok, %{total: 105}}
      iex> # The total does not change, so the output is suppressed.
      iex> {:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 3, updates: [amount.(2, 0)]})
      iex> report.suppressed
      [{:account, :total}]
      iex> # Sequence number 2 was already applied.
      iex> {:ok, engine, report} = Incremental.run_epoch(engine, %{epoch: 4, updates: [amount.(2, 9)]})
      iex> report.ignored
      [%{reason: :duplicate, node: :account, port: :amounts, seq: 2}]
      iex> # Sequence number 3 is missing.
      iex> {:error, error} = Incremental.run_epoch(engine, %{epoch: 5, updates: [amount.(4, 9)]})
      iex> {error.reason, error.details}
      {:event_gap, {:amounts, 2, 4}}
      iex> # The PE rejects the amount.
      iex> {:error, error} = Incremental.run_epoch(engine, %{epoch: 5, updates: [amount.(3, "9")]})
      iex> {error.reason, error.node, error.details}
      {:pe_error, :account, {:invalid_amount, "9"}}
      iex> # Epoch 4 is already committed.
      iex> {:error, error} = Incremental.run_epoch(engine, %{epoch: 4, updates: []})
      iex> error.reason
      :stale_epoch

  """
  @spec run_epoch(t(), batch()) :: {:ok, t(), report()} | {:error, Error.t()}
  def run_epoch(%__MODULE__{} = engine, batch) when is_map(batch) do
    started = System.monotonic_time()

    with {:ok, epoch} <- fetch_epoch(engine, batch),
         {:ok, updates} <- fetch_updates(batch),
         {:ok, working, ignored, dirty} <- apply_updates(engine, updates),
         {:ok, evaluated, report} <- evaluate(working, epoch, dirty) do
      report = Map.merge(report, %{epoch: epoch, ignored: ignored})
      emit_telemetry(started, report)
      {:ok, %{evaluated | epoch: epoch}, report}
    end
  end

  @doc """
  Returns the committed state of a node.

  ## Examples

      iex> alias ExSystolic.{Examples.RunningTotal, Incremental, Space.Graph}
      iex> graph = Graph.new() |> Graph.add_node(:account) |> Graph.add_input(:account, :opening)
      iex> {:ok, engine} = Incremental.new(graph, %{account: RunningTotal})
      iex> Incremental.node_state(engine, :account)
      {:ok, 0}
      iex> {:error, error} = Incremental.node_state(engine, :missing)
      iex> error.reason
      :unknown_node

  """
  @spec node_state(t(), node_id()) :: {:ok, IncrementalPE.state()} | {:error, Error.t()}
  def node_state(%__MODULE__{} = engine, id) do
    with {:ok, node} <- fetch_node(engine, id), do: {:ok, node.state}
  end

  @doc """
  Returns the committed outputs of a node.

  Each `:latest` port has its current value.  Each `:events` port has the
  events from the node's last evaluation.  A port that has not been
  written is absent.

  ## Examples

      iex> alias ExSystolic.{Examples.RunningTotal, Incremental, Space.Graph}
      iex> graph = Graph.new() |> Graph.add_node(:account) |> Graph.add_input(:account, :opening)
      iex> {:ok, engine} = Incremental.new(graph, %{account: RunningTotal})
      iex> Incremental.node_outputs(engine, :account)
      {:ok, %{}}
      iex> update = %{type: :latest, node: :account, port: :opening, revision: 1, value: 7}
      iex> {:ok, engine, _report} = Incremental.run_epoch(engine, %{epoch: 1, updates: [update]})
      iex> Incremental.node_outputs(engine, :account)
      {:ok, %{total: 7}}
      iex> {:error, error} = Incremental.node_outputs(engine, :missing)
      iex> error.reason
      :unknown_node

  """
  @spec node_outputs(t(), node_id()) :: {:ok, IncrementalPE.outputs()} | {:error, Error.t()}
  def node_outputs(%__MODULE__{} = engine, id) do
    with {:ok, node} <- fetch_node(engine, id) do
      {:ok, Map.merge(node.latest_out, node.events_out)}
    end
  end

  # -- Construction ---------------------------------------------------------

  defp validate_graph(graph) do
    case Graph.validate(graph) do
      {:ok, _graph} -> :ok
      {:error, errors} -> {:error, Error.new(:invalid_graph, details: errors)}
    end
  end

  defp validate_latency(graph) do
    case for edge <- Graph.edges(graph), edge.latency != 1, do: {edge.from, edge.to, edge.latency} do
      [] -> :ok
      bad -> {:error, Error.new(:invalid_latency, details: bad)}
    end
  end

  defp validate_pe_nodes(graph, pes) do
    known = Map.new(Graph.nodes(graph), &{&1, true})
    unknown = pes |> Map.keys() |> Enum.reject(&is_map_key(known, &1)) |> Enum.sort()

    case Graph.validate_pes(graph, pes) do
      {:error, missing} -> {:error, Error.new(:missing_pe, details: missing)}
      :ok when unknown != [] -> {:error, Error.new(:unknown_node, details: unknown)}
      :ok -> :ok
    end
  end

  defp init_nodes(graph, pes) do
    external = Map.new(Graph.inputs(graph), &{&1, true})

    reduce_ok(Graph.nodes(graph), %{}, fn id, nodes ->
      with {:ok, node} <- init_node(id, Map.fetch!(pes, id), external) do
        {:ok, Map.put(nodes, id, node)}
      end
    end)
  end

  defp init_node(id, pe, external) do
    with {:ok, mod, opts} <- fetch_pe(id, pe),
         {:ok, declared} <- call(id, :ports, fn -> IncrementalPE.port_list(mod, opts) end),
         {:ok, ports} <- normalize_ports(id, declared),
         {:ok, state} <- call(id, :init, fn -> mod.init(opts) end) do
      {:ok, new_node(id, mod, state, ports, external)}
    end
  end

  defp fetch_pe(id, pe) do
    case pe do
      {mod, opts} when is_atom(mod) and is_list(opts) -> check_pe(id, mod, opts)
      mod when is_atom(mod) -> check_pe(id, mod, [])
      other -> {:error, Error.new(:invalid_pe, node: id, details: other)}
    end
  end

  defp check_pe(id, mod, opts) do
    if IncrementalPE.implemented_by?(mod) do
      {:ok, mod, opts}
    else
      {:error, Error.new(:invalid_pe, node: id, details: mod)}
    end
  end

  # `inputs` and `outputs` keep the declaration order.  Reports and traces
  # follow it, because the order of a map can differ between VM runs.
  defp new_node(id, mod, state, ports, external) do
    ports = Enum.map(ports, &Map.put(&1, :external?, is_map_key(external, {id, &1.name})))
    {inputs, outputs} = Enum.split_with(ports, &(&1.dir == :in))

    %{
      mod: mod,
      state: state,
      ports: Map.new(ports, &{&1.name, &1}),
      inputs: inputs,
      outputs: outputs,
      # Current value of each `:latest` input.
      latest_in: %{},
      # Undelivered events of each `:events` input, newest first.
      pending: %{},
      # Last version accepted on each input: a revision, a sequence number,
      # or the version of the upstream output.
      in_versions: %{},
      # Inputs that changed since the last evaluation.
      causes: %{},
      latest_out: %{},
      events_out: %{},
      out_versions: %{}
    }
  end

  defp normalize_ports(id, declared) when is_list(declared) do
    with {:ok, ports} <- reduce_ok(declared, [], &normalize_port(id, &1, &2)) do
      ports = Enum.reverse(ports)
      names = Enum.map(ports, & &1.name)

      case Enum.uniq(names -- Enum.uniq(names)) do
        [] -> {:ok, ports}
        repeated -> port_spec_error(id, {:duplicate_names, repeated})
      end
    end
  end

  defp normalize_ports(id, declared), do: port_spec_error(id, declared)

  defp normalize_port(id, %{name: name, dir: dir, kind: kind} = spec, acc)
       when dir in [:in, :out] and kind in [:latest, :events] do
    required = Map.get(spec, :required, dir == :in and kind == :latest)

    if valid_port_name?(name) and is_boolean(required) do
      {:ok, [%{name: name, dir: dir, kind: kind, required: required} | acc]}
    else
      port_spec_error(id, spec)
    end
  end

  defp normalize_port(id, spec, _acc), do: port_spec_error(id, spec)

  defp valid_port_name?({name, _index}), do: is_atom(name)
  defp valid_port_name?(name), do: is_atom(name)

  defp port_spec_error(id, details) do
    {:error, Error.new(:invalid_port_spec, node: id, details: details)}
  end

  defp validate_edge_ports(graph, nodes) do
    each_ok(Graph.edges(graph), fn edge ->
      with {:ok, from} <- fetch_declared(nodes, edge.from, :out),
           {:ok, to} <- fetch_declared(nodes, edge.to, :in) do
        check_same_kind(edge, from.kind, to.kind)
      end
    end)
  end

  defp check_same_kind(_edge, kind, kind), do: :ok

  defp check_same_kind(edge, from_kind, to_kind) do
    details = {edge.from, edge.to, from_kind, to_kind}
    {:error, Error.new(:port_kind_mismatch, details: details)}
  end

  defp validate_external_ports(graph, nodes) do
    each_ok(Graph.inputs(graph), fn endpoint ->
      with {:ok, _spec} <- fetch_declared(nodes, endpoint, :in), do: :ok
    end)
  end

  defp fetch_declared(nodes, {id, port}, dir) do
    case Map.fetch!(nodes, id).ports do
      %{^port => %{dir: ^dir} = spec} -> {:ok, spec}
      _ports -> {:error, Error.new(:invalid_port, node: id, details: port)}
    end
  end

  defp validate_connected(graph, nodes) do
    internal = Map.new(Graph.edges(graph), &{&1.to, true})

    unconnected =
      for id <- Graph.nodes(graph),
          port <- Map.fetch!(nodes, id).inputs,
          port.required and not port.external?,
          not is_map_key(internal, {id, port.name}),
          do: {id, port.name}

    if unconnected == [] do
      :ok
    else
      {:error, Error.new(:unconnected_port, details: unconnected)}
    end
  end

  # -- Applying a batch -----------------------------------------------------

  defp fetch_epoch(engine, batch) do
    epoch = Map.get(batch, :epoch)

    cond do
      not is_integer(epoch) ->
        {:error, Error.new(:invalid_epoch, details: epoch)}

      is_integer(engine.epoch) and epoch <= engine.epoch ->
        {:error, Error.new(:stale_epoch, details: {epoch, engine.epoch})}

      true ->
        {:ok, epoch}
    end
  end

  defp fetch_updates(batch) do
    case {Map.drop(batch, @batch_keys), batch} do
      {extra, _batch} when extra != %{} ->
        unknown = extra |> Map.keys() |> Enum.sort()
        {:error, Error.new(:invalid_batch, details: {:unknown_keys, unknown})}

      {_none, %{updates: updates}} when is_list(updates) ->
        {:ok, updates}

      {_none, %{updates: updates}} ->
        {:error, Error.new(:invalid_batch, details: {:updates_not_a_list, updates})}

      _no_updates ->
        {:error, Error.new(:invalid_batch, details: :missing_updates)}
    end
  end

  defp apply_updates(engine, updates) do
    result =
      reduce_ok(updates, {engine, [], []}, fn update, {acc, ignored, dirty} ->
        case apply_update(acc, update) do
          {:ok, node} ->
            {:ok, {put_node(acc, update.node, node), ignored, [update.node | dirty]}}

          {:ignored, info} ->
            {:ok, {acc, [info | ignored], dirty}}

          {:error, error} ->
            {:error, error}
        end
      end)

    with {:ok, {engine, ignored, dirty}} <- result do
      {:ok, engine, Enum.reverse(ignored), dirty}
    end
  end

  defp apply_update(engine, %{type: :latest, value: value} = update) do
    with {:ok, node, last} <- fetch_external(engine, update, :latest),
         {:ok, revision} <- fetch_positive(update, :revision) do
      if revision <= last do
        {:ignored, %{reason: :stale, node: update.node, port: update.port, revision: revision}}
      else
        {:ok, deliver(node, update.port, {:latest, value}, revision)}
      end
    end
  end

  defp apply_update(engine, %{type: :event, value: value} = update) do
    with {:ok, node, last} <- fetch_external(engine, update, :events),
         {:ok, seq} <- fetch_positive(update, :seq) do
      cond do
        seq <= last ->
          {:ignored, %{reason: :duplicate, node: update.node, port: update.port, seq: seq}}

        seq != last + 1 ->
          {:error, Error.new(:event_gap, node: update.node, details: {update.port, last, seq})}

        true ->
          {:ok, deliver(node, update.port, {:events, [value]}, seq)}
      end
    end
  end

  defp apply_update(_engine, %{type: type} = update) when type in [:latest, :event] do
    {:error, Error.new(:invalid_input, node: Map.get(update, :node), details: {:missing, :value})}
  end

  defp apply_update(_engine, update) do
    {:error, Error.new(:invalid_input, details: update)}
  end

  defp fetch_external(engine, update, kind) do
    port = Map.get(update, :port)

    with {:ok, node} <- fetch_node(engine, Map.get(update, :node)) do
      case node.ports do
        %{^port => %{dir: :in, kind: ^kind, external?: true}} ->
          {:ok, node, Map.get(node.in_versions, port, 0)}

        _ports ->
          {:error, Error.new(:invalid_port, node: update.node, details: port)}
      end
    end
  end

  defp fetch_node(engine, id) do
    case engine.nodes do
      %{^id => node} -> {:ok, node}
      _nodes -> {:error, Error.new(:unknown_node, details: id)}
    end
  end

  defp fetch_positive(update, key) do
    case Map.get(update, key) do
      n when is_integer(n) and n >= 1 ->
        {:ok, n}

      other ->
        {:error, Error.new(:invalid_input, node: update.node, details: {key, other})}
    end
  end

  defp put_node(engine, id, node), do: %{engine | nodes: Map.put(engine.nodes, id, node)}

  # Stores a new input on a node, for external updates and internal edges.
  defp deliver(node, port, {:latest, value}, version) do
    node = %{node | latest_in: Map.put(node.latest_in, port, value)}
    mark_changed(node, port, version)
  end

  defp deliver(node, port, {:events, events}, version) do
    pending = Enum.reverse(events, Map.get(node.pending, port, []))
    mark_changed(%{node | pending: Map.put(node.pending, port, pending)}, port, version)
  end

  defp mark_changed(node, port, version) do
    %{
      node
      | in_versions: Map.put(node.in_versions, port, version),
        causes: Map.put(node.causes, port, true)
    }
  end

  # -- Evaluation -----------------------------------------------------------

  # The queue is a set of `{topological index, node ID}`.  An edge always
  # leads to a higher index, so a node is never queued again after it runs.
  defp evaluate(engine, epoch, dirty) do
    queue = enqueue(:gb_sets.new(), engine.index, dirty)
    evaluate_queue(queue, engine, epoch, %{evaluated: [], waiting: [], suppressed: []})
  end

  defp evaluate_queue(queue, engine, epoch, acc) do
    if :gb_sets.is_empty(queue) do
      {:ok, engine, finish_report(engine, acc)}
    else
      {{_index, id}, queue} = :gb_sets.take_smallest(queue)
      node = Map.fetch!(engine.nodes, id)

      if ready?(node) do
        evaluate_node(queue, engine, epoch, acc, id, node)
      else
        evaluate_queue(queue, engine, epoch, %{acc | waiting: [id | acc.waiting]})
      end
    end
  end

  defp evaluate_node(queue, engine, epoch, acc, id, node) do
    with {:ok, engine, affected, suppressed} <- run_node(engine, epoch, id, node) do
      acc = %{
        acc
        | evaluated: [id | acc.evaluated],
          suppressed: Enum.reduce(suppressed, acc.suppressed, &[{id, &1} | &2])
      }

      queue |> enqueue(engine.index, affected) |> evaluate_queue(engine, epoch, acc)
    end
  end

  defp enqueue(queue, index, ids) do
    Enum.reduce(ids, queue, &:gb_sets.add_element({Map.fetch!(index, &1), &1}, &2))
  end

  defp finish_report(engine, acc) do
    %{
      evaluated: Enum.reverse(acc.evaluated),
      waiting: Enum.reverse(acc.waiting),
      suppressed: Enum.reverse(acc.suppressed),
      skipped: map_size(engine.nodes) - length(acc.evaluated) - length(acc.waiting)
    }
  end

  defp ready?(node) do
    Enum.all?(node.inputs, fn
      %{required: false} -> true
      %{kind: :latest, name: name} -> is_map_key(node.latest_in, name)
      %{kind: :events, name: name} -> is_map_key(node.pending, name)
    end)
  end

  defp run_node(engine, epoch, id, node) do
    context = %{node: id, epoch: epoch}
    inputs = build_inputs(node)
    started = System.monotonic_time(:microsecond)
    result = call(id, :update, fn -> node.mod.update(node.state, inputs, context) end)
    duration = System.monotonic_time(:microsecond) - started

    with {:ok, returned} <- result,
         {:ok, state, outputs} <- check_update(id, returned),
         :ok <- check_outputs(id, node, outputs),
         {:ok, written} <- write_outputs(id, node, outputs) do
      {engine, affected} = commit_node(engine, id, %{node | state: state}, written)

      event = %Trace.Event{
        epoch: epoch,
        step: Map.fetch!(engine.index, id),
        node: id,
        input_versions: node.in_versions,
        output_versions: written.out_versions,
        changed: Enum.reverse(written.changed),
        suppressed: Enum.reverse(written.suppressed),
        provenance: provenance(node),
        state_before: node.state,
        state_after: state,
        duration_us: duration
      }

      engine = %{engine | trace: Trace.record(engine.trace, event)}
      {:ok, engine, affected, event.suppressed}
    end
  end

  defp build_inputs(node) do
    for %{kind: :events, name: name} <- node.inputs, into: node.latest_in do
      {name, node.pending |> Map.get(name, []) |> Enum.reverse()}
    end
  end

  defp provenance(node) do
    for %{name: name} <- node.inputs, is_map_key(node.causes, name) do
      {name, Map.fetch!(node.in_versions, name)}
    end
  end

  defp check_update(_id, {:ok, state, outputs}) when is_map(outputs), do: {:ok, state, outputs}

  defp check_update(id, {:error, reason}) do
    {:error, Error.new(:pe_error, node: id, details: reason)}
  end

  defp check_update(id, other), do: invalid_return(id, :update, other)

  defp check_outputs(id, node, outputs) do
    undeclared =
      for {port, _value} <- outputs, not match?(%{^port => %{dir: :out}}, node.ports), do: port

    not_a_list =
      Enum.find(node.outputs, fn %{kind: kind, name: name} ->
        kind == :events and not is_list(Map.get(outputs, name, []))
      end)

    cond do
      undeclared != [] ->
        details = {:undeclared_ports, Enum.sort(undeclared)}
        {:error, Error.new(:invalid_output, node: id, details: details)}

      not_a_list != nil ->
        details = {:not_a_list, not_a_list.name, Map.fetch!(outputs, not_a_list.name)}
        {:error, Error.new(:invalid_output, node: id, details: details)}

      true ->
        :ok
    end
  end

  # `deliveries` holds what must be sent downstream from each output port.
  defp write_outputs(id, node, outputs) do
    written = %{
      latest_out: node.latest_out,
      events_out: %{},
      out_versions: node.out_versions,
      deliveries: %{},
      changed: [],
      suppressed: []
    }

    node.outputs
    |> Enum.filter(&is_map_key(outputs, &1.name))
    |> reduce_ok(written, fn %{name: name, kind: kind}, acc ->
      write_output(kind, id, node, name, Map.fetch!(outputs, name), acc)
    end)
  end

  defp write_output(:latest, id, node, name, value, acc) do
    with {:ok, unchanged?} <- unchanged?(id, node, name, value) do
      if unchanged? do
        {:ok, %{acc | suppressed: [name | acc.suppressed]}}
      else
        acc = send_output(acc, name, {:latest, value})
        latest_out = Map.put(acc.latest_out, name, value)
        {:ok, %{acc | latest_out: latest_out, changed: [name | acc.changed]}}
      end
    end
  end

  defp write_output(:events, _id, _node, name, events, acc) do
    acc = if events == [], do: acc, else: send_output(acc, name, {:events, events})
    {:ok, %{acc | events_out: Map.put(acc.events_out, name, events)}}
  end

  defp send_output(acc, name, delivery) do
    %{
      acc
      | deliveries: Map.put(acc.deliveries, name, delivery),
        out_versions: Map.update(acc.out_versions, name, 1, &(&1 + 1))
    }
  end

  defp unchanged?(id, node, name, value) do
    case node.latest_out do
      %{^name => previous} ->
        compare = fn -> IncrementalPE.equal?(node.mod, name, previous, value) end

        with {:ok, result} when not is_boolean(result) <- call(id, :compare, compare) do
          invalid_return(id, :compare, result)
        end

      _never_written ->
        {:ok, false}
    end
  end

  defp commit_node(engine, id, node, written) do
    committed = %{
      node
      | pending: %{},
        causes: %{},
        latest_out: written.latest_out,
        events_out: written.events_out,
        out_versions: written.out_versions
    }

    engine |> put_node(id, committed) |> send_downstream(id, written)
  end

  defp send_downstream(engine, _id, %{deliveries: none}) when none == %{}, do: {engine, []}

  defp send_downstream(engine, id, written) do
    engine.out_edges
    |> Map.get(id, [])
    |> Enum.reduce({engine, []}, fn %{from: {_id, port}, to: {to, to_port}}, {acc, affected} ->
      case written.deliveries do
        %{^port => delivery} ->
          version = Map.fetch!(written.out_versions, port)
          dest = acc.nodes |> Map.fetch!(to) |> deliver(to_port, delivery, version)
          {put_node(acc, to, dest), [to | affected]}

        _nothing_sent ->
          {acc, affected}
      end
    end)
  end

  # -- Helpers --------------------------------------------------------------

  # Runs a PE callback.  Every kind of failure becomes an error that names
  # the node, so a faulty PE cannot crash the caller.
  defp call(id, callback, fun) do
    {:ok, fun.()}
  rescue
    exception -> callback_failed(id, callback, :error, exception, __STACKTRACE__)
  catch
    kind, reason -> callback_failed(id, callback, kind, reason, __STACKTRACE__)
  end

  defp callback_failed(id, callback, kind, reason, stacktrace) do
    details = {:callback_failed, callback, kind, reason, stacktrace}
    {:error, Error.new(:pe_error, node: id, details: details)}
  end

  defp invalid_return(id, callback, value) do
    {:error, Error.new(:pe_error, node: id, details: {:invalid_return, callback, value})}
  end

  defp reduce_ok(enumerable, acc, fun) do
    Enum.reduce_while(enumerable, {:ok, acc}, fn item, {:ok, acc} ->
      case fun.(item, acc) do
        {:ok, acc} -> {:cont, {:ok, acc}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp each_ok(enumerable, fun) do
    Enum.find_value(enumerable, :ok, fn item ->
      with :ok <- fun.(item), do: nil
    end)
  end

  defp emit_telemetry(started, report) do
    :telemetry.execute(
      [:ex_systolic, :incremental, :epoch],
      %{
        duration: System.monotonic_time() - started,
        evaluated: length(report.evaluated),
        skipped: report.skipped
      },
      %{epoch: report.epoch}
    )
  end
end
