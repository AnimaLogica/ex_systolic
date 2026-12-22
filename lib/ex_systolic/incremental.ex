defmodule ExSystolic.Incremental do
  @moduledoc """
  Deterministic incremental evaluation of a directed acyclic graph.

  An epoch is one input batch and the coherent result it produces.
  Each node runs at most once per epoch, in topological order, after
  its affected upstream nodes.

  Clocked `ExSystolic.PE` modules are rejected.  Incremental nodes
  implement `ExSystolic.IncrementalPE`.

  ## Entry point

      {:ok, engine} = Incremental.new(graph, pes, trace: :disabled)
      {:ok, engine, report} = Incremental.run_epoch(engine, batch)

  The engine value is immutable.  A checkpoint is simply an engine
  value the application kept.  Corrections replay a corrected event
  sequence from a clean state or from such a checkpoint.

  Reusing an event sequence number with a different payload cannot be
  detected.  A changed payload is a correction and requires replay.
  """

  alias ExSystolic.Incremental.Error
  alias ExSystolic.Incremental.Trace
  alias ExSystolic.IncrementalPE
  alias ExSystolic.Space.Graph

  @type node_id :: Graph.node_id()

  @type report :: %{
          epoch: integer(),
          evaluated: [node_id()],
          waiting: [node_id()],
          suppressed: [{node_id(), ExSystolic.Space.port_name()}],
          ignored: [map()],
          skipped: non_neg_integer()
        }

  @type t :: %__MODULE__{
          graph: Graph.t(),
          nodes: map(),
          order: [node_id()],
          index: %{node_id() => non_neg_integer()},
          epoch: integer() | nil,
          trace: Trace.t()
        }

  defstruct [:graph, :nodes, :order, :index, :epoch, :trace]

  @doc """
  Builds an incremental engine.

  `pes` is a map of `node_id => module` or `node_id => {module, opts}`.

  Options:
  - `:trace` -- `:disabled` (default), `:full`, or `{:bounded, n}`
  """
  @spec new(Graph.t(), map(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def new(%Graph{} = graph, pes, opts \\ []) when is_map(pes) do
    with {:ok, graph} <- validate_graph(graph),
         :ok <- validate_latency(graph),
         :ok <- validate_pes(graph, pes),
         {:ok, nodes} <- init_nodes(graph, pes),
         :ok <- validate_port_kinds(graph, nodes) do
      order = Graph.topological_order(graph)
      index = order |> Enum.with_index() |> Map.new()

      {:ok,
       %__MODULE__{
         graph: graph,
         nodes: nodes,
         order: order,
         index: index,
         epoch: nil,
         trace: Trace.new(Keyword.get(opts, :trace, :disabled))
       }}
    end
  end

  @doc """
  Applies one input batch and runs the epoch to completion.

  On error the previous engine remains usable.
  """
  @spec run_epoch(t(), map()) :: {:ok, t(), report()} | {:error, Error.t()}
  def run_epoch(%__MODULE__{} = engine, batch) when is_map(batch) do
    started = System.monotonic_time()

    with {:ok, epoch} <- fetch_epoch(engine, batch),
         {:ok, working, ignored, dirty} <- apply_batch(engine, batch) do
      case evaluate(working, epoch, dirty) do
        {:ok, evaluated_engine, report} ->
          committed = %{evaluated_engine | epoch: epoch}
          emit_telemetry(started, epoch, report)
          {:ok, committed, %{report | ignored: ignored, epoch: epoch}}

        {:error, error} ->
          {:error, error}
      end
    end
  end

  @doc """
  Returns the committed state of a node.
  """
  @spec node_state(t(), node_id()) :: {:ok, term()} | {:error, Error.t()}
  def node_state(%__MODULE__{nodes: nodes}, id) do
    case Map.fetch(nodes, id) do
      {:ok, node} -> {:ok, node.state}
      :error -> {:error, Error.new(:unknown_node, details: id)}
    end
  end

  @doc """
  Returns the committed `:latest` outputs and last emitted `:events` of a node.
  """
  @spec node_outputs(t(), node_id()) :: {:ok, map()} | {:error, Error.t()}
  def node_outputs(%__MODULE__{nodes: nodes}, id) do
    case Map.fetch(nodes, id) do
      {:ok, node} ->
        latest = Map.new(node.latest_out, fn {port, {value, _v}} -> {port, value} end)
        {:ok, Map.merge(latest, node.last_events_out)}

      :error ->
        {:error, Error.new(:unknown_node, details: id)}
    end
  end

  defp validate_graph(graph) do
    case Graph.validate(graph) do
      {:ok, graph} -> {:ok, graph}
      {:error, errors} -> {:error, Error.new(:invalid_graph, details: errors)}
    end
  end

  defp validate_latency(graph) do
    bad = Enum.filter(graph.edges, &(&1.latency != 1))

    if bad == [] do
      :ok
    else
      {:error, Error.new(:invalid_latency, details: Enum.map(bad, &{&1.from, &1.to, &1.latency}))}
    end
  end

  defp validate_pes(graph, pes) do
    case Graph.validate_pes(graph, pes) do
      :ok ->
        Enum.reduce_while(graph.nodes, :ok, fn id, :ok ->
          check_incremental_pe(id, Map.fetch!(pes, id))
        end)

      {:error, missing} ->
        {:error, Error.new(:missing_pe, details: missing)}
    end
  end

  defp check_incremental_pe(id, pe) do
    {mod, _opts} = normalize_pe(pe)

    if IncrementalPE.implemented_by?(mod) do
      {:cont, :ok}
    else
      {:halt, {:error, Error.new(:invalid_pe, node: id, details: mod)}}
    end
  end

  defp normalize_pe({mod, opts}) when is_atom(mod) and is_list(opts), do: {mod, opts}
  defp normalize_pe(mod) when is_atom(mod), do: {mod, []}

  defp init_nodes(graph, pes) do
    nodes =
      Map.new(graph.nodes, fn id ->
        {mod, opts} = normalize_pe(Map.fetch!(pes, id))
        ports = Map.new(IncrementalPE.port_list(mod, opts), &{&1.name, normalize_port(&1)})

        {id,
         %{
           mod: mod,
           state: mod.init(opts),
           ports: ports,
           latest_in: %{},
           latest_out: %{},
           pending_events: %{},
           last_events_out: %{},
           latest_rev: %{},
           event_seq: %{},
           out_version: %{},
           dirty?: false
         }}
      end)

    {:ok, nodes}
  end

  defp normalize_port(spec) do
    Map.put_new(spec, :required, spec.dir == :in)
  end

  defp validate_port_kinds(graph, nodes) do
    Enum.reduce_while(graph.edges, :ok, fn edge, :ok ->
      {from_node, from_port} = edge.from
      {to_node, to_port} = edge.to
      from_spec = get_in(nodes, [from_node, :ports, from_port])
      to_spec = get_in(nodes, [to_node, :ports, to_port])

      cond do
        is_nil(from_spec) or from_spec.dir != :out ->
          {:halt, {:error, Error.new(:invalid_port, node: from_node, details: from_port)}}

        is_nil(to_spec) or to_spec.dir != :in ->
          {:halt, {:error, Error.new(:invalid_port, node: to_node, details: to_port)}}

        from_spec.kind != to_spec.kind ->
          {:halt,
           {:error,
            Error.new(:port_kind_mismatch,
              details: {edge.from, edge.to, from_spec.kind, to_spec.kind}
            )}}

        true ->
          {:cont, :ok}
      end
    end)
  end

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

  defp apply_batch(engine, batch) do
    updates = Map.get(batch, :updates, [])

    Enum.reduce_while(updates, {:ok, engine, [], MapSet.new()}, fn update,
                                                                   {:ok, acc, ignored, dirty} ->
      case apply_update(acc, update) do
        {:ok, next, :accepted, node} ->
          {:cont, {:ok, next, ignored, MapSet.put(dirty, node)}}

        {:ok, next, {:ignored, info}} ->
          {:cont, {:ok, next, ignored ++ [info], dirty}}

        {:error, error} ->
          {:halt, {:error, error}}
      end
    end)
  end

  defp apply_update(engine, %{type: :latest} = update) do
    with {:ok, node} <- fetch_input_port(engine, update, :latest),
         {:ok, revision} <- fetch_int(update, :revision) do
      last = Map.get(node.latest_rev, update.port, 0)

      if revision <= last do
        {:ok, engine,
         {:ignored, %{reason: :stale, node: update.node, port: update.port, revision: revision}}}
      else
        node = %{
          node
          | latest_in: Map.put(node.latest_in, update.port, {update.value, revision}),
            latest_rev: Map.put(node.latest_rev, update.port, revision),
            dirty?: true
        }

        {:ok, put_node(engine, update.node, node), :accepted, update.node}
      end
    else
      {:error, error} -> {:error, error}
    end
  end

  defp apply_update(engine, %{type: :event} = update) do
    with {:ok, node} <- fetch_input_port(engine, update, :events),
         {:ok, seq} <- fetch_int(update, :seq) do
      last = Map.get(node.event_seq, update.port, 0)

      cond do
        seq <= last ->
          {:ok, engine,
           {:ignored, %{reason: :duplicate, node: update.node, port: update.port, seq: seq}}}

        seq != last + 1 ->
          {:error, Error.new(:event_gap, node: update.node, details: {update.port, last, seq})}

        true ->
          pending = Map.get(node.pending_events, update.port, [])

          node = %{
            node
            | pending_events:
                Map.put(node.pending_events, update.port, pending ++ [update.value]),
              event_seq: Map.put(node.event_seq, update.port, seq),
              dirty?: true
          }

          {:ok, put_node(engine, update.node, node), :accepted, update.node}
      end
    else
      {:error, error} -> {:error, error}
    end
  end

  defp apply_update(_engine, update) do
    {:error, Error.new(:invalid_input, details: update)}
  end

  defp fetch_input_port(engine, update, kind) do
    node_id = Map.get(update, :node)
    port = Map.get(update, :port)

    with {:ok, node} <- fetch_node(engine, node_id),
         {:ok, spec} <- fetch_port(node, port),
         :ok <- check_input_port(engine, node_id, port, spec, kind) do
      {:ok, node}
    end
  end

  defp check_input_port(engine, node_id, port, spec, kind) do
    if spec.dir == :in and spec.kind == kind and external_input?(engine.graph, node_id, port) do
      :ok
    else
      {:error, Error.new(:invalid_port, node: node_id, details: port)}
    end
  end

  defp external_input?(graph, node, port), do: {node, port} in graph.inputs

  defp fetch_node(engine, id) do
    case Map.fetch(engine.nodes, id) do
      {:ok, node} -> {:ok, node}
      :error -> {:error, Error.new(:unknown_node, details: id)}
    end
  end

  defp fetch_port(node, port) do
    case Map.fetch(node.ports, port) do
      {:ok, spec} -> {:ok, spec}
      :error -> {:error, Error.new(:invalid_port, details: port)}
    end
  end

  defp fetch_int(map, key) do
    case Map.get(map, key) do
      n when is_integer(n) and n >= 1 -> {:ok, n}
      other -> {:error, Error.new(:invalid_input, details: {key, other})}
    end
  end

  defp put_node(engine, id, node), do: %{engine | nodes: Map.put(engine.nodes, id, node)}

  defp evaluate(engine, epoch, dirty) do
    queue = dirty |> MapSet.to_list() |> Enum.sort_by(&Map.fetch!(engine.index, &1))
    do_evaluate(engine, epoch, queue, %{}, [], [], [])
  end

  defp do_evaluate(engine, _epoch, [], _seen, evaluated, waiting, suppressed) do
    skipped = length(engine.order) - length(evaluated)

    {:ok, engine,
     %{
       epoch: nil,
       evaluated: evaluated,
       waiting: waiting,
       suppressed: suppressed,
       ignored: [],
       skipped: skipped
     }}
  end

  defp do_evaluate(engine, epoch, [id | rest], seen, evaluated, waiting, suppressed) do
    if Map.has_key?(seen, id) do
      do_evaluate(engine, epoch, rest, seen, evaluated, waiting, suppressed)
    else
      evaluate_node(engine, epoch, id, rest, seen, evaluated, waiting, suppressed)
    end
  end

  defp evaluate_node(engine, epoch, id, rest, seen, evaluated, waiting, suppressed) do
    node = Map.fetch!(engine.nodes, id)

    if ready?(node) do
      commit_evaluation(engine, epoch, id, rest, seen, evaluated, waiting, suppressed)
    else
      do_evaluate(engine, epoch, rest, seen, evaluated, waiting ++ [id], suppressed)
    end
  end

  defp commit_evaluation(engine, epoch, id, rest, seen, evaluated, waiting, suppressed) do
    node = Map.fetch!(engine.nodes, id)

    case run_node(engine, id, node, epoch) do
      {:ok, next, newly_dirty, node_suppressed} ->
        queue =
          (rest ++ newly_dirty)
          |> Enum.uniq()
          |> Enum.sort_by(&Map.fetch!(next.index, &1))

        do_evaluate(
          next,
          epoch,
          queue,
          Map.put(seen, id, true),
          evaluated ++ [id],
          waiting,
          suppressed ++ node_suppressed
        )

      {:error, error} ->
        {:error, error}
    end
  end

  defp ready?(node) do
    node.ports
    |> Map.values()
    |> Enum.filter(&(&1.dir == :in and &1.required))
    |> Enum.all?(&port_ready?(node, &1))
  end

  defp port_ready?(node, %{kind: :latest, name: name}) do
    Map.has_key?(node.latest_in, name)
  end

  defp port_ready?(node, %{kind: :events, name: name}) do
    Map.get(node.pending_events, name, []) != []
  end

  defp run_node(engine, id, node, epoch) do
    inputs = build_inputs(node)
    context = %{node: id, epoch: epoch}
    started = System.monotonic_time(:microsecond)

    result =
      try do
        node.mod.update(node.state, inputs, context)
      rescue
        exception -> {:error, {:exception, exception}}
      end

    duration = System.monotonic_time(:microsecond) - started

    case result do
      {:ok, new_state, outputs} when is_map(outputs) ->
        commit_node(engine, id, node, new_state, outputs, inputs, epoch, duration)

      {:error, reason} ->
        {:error, Error.new(:pe_error, node: id, details: reason)}

      other ->
        {:error, Error.new(:pe_error, node: id, details: other)}
    end
  end

  defp build_inputs(node) do
    Enum.reduce(node.ports, %{}, fn {name, spec}, acc ->
      put_input(acc, node, name, spec)
    end)
  end

  defp put_input(acc, _node, _name, %{dir: :out}), do: acc

  defp put_input(acc, node, name, %{dir: :in, kind: :latest}) do
    case Map.get(node.latest_in, name) do
      {value, _v} -> Map.put(acc, name, value)
      nil -> acc
    end
  end

  defp put_input(acc, node, name, %{dir: :in, kind: :events}) do
    Map.put(acc, name, Map.get(node.pending_events, name, []))
  end

  defp commit_node(engine, id, node, new_state, outputs, inputs, epoch, duration) do
    state_before = node.state

    {latest_out, out_version, changed, suppressed_ports, events_out} =
      commit_outputs(node, outputs)

    cleared_pending =
      node.ports
      |> Enum.filter(fn {_n, spec} -> spec.dir == :in and spec.kind == :events end)
      |> Enum.reduce(node.pending_events, fn {name, _}, acc -> Map.put(acc, name, []) end)

    committed = %{
      node
      | state: new_state,
        latest_out: latest_out,
        out_version: out_version,
        last_events_out: events_out,
        pending_events: cleared_pending,
        dirty?: false
    }

    engine = put_node(engine, id, committed)
    {engine, newly_dirty} = propagate(engine, id, changed, events_out)

    event = %Trace.Event{
      epoch: epoch,
      step: Map.fetch!(engine.index, id),
      node: id,
      input_versions: input_versions(node),
      output_versions: out_version,
      changed: Enum.map(changed, &elem(&1, 0)),
      suppressed: suppressed_ports,
      provenance: provenance(inputs, node),
      state_before: state_before,
      state_after: new_state,
      duration_us: duration
    }

    engine = %{engine | trace: Trace.record(engine.trace, event)}
    suppressed = Enum.map(suppressed_ports, &{id, &1})
    {:ok, engine, newly_dirty, suppressed}
  end

  defp commit_outputs(node, outputs) do
    Enum.reduce(node.ports, {node.latest_out, node.out_version, [], [], %{}}, fn {name, spec},
                                                                                 {latest,
                                                                                  versions,
                                                                                  changed,
                                                                                  suppressed,
                                                                                  events} ->
      commit_output(node, outputs, name, spec, {latest, versions, changed, suppressed, events})
    end)
    |> then(fn {latest, versions, changed, suppressed, events} ->
      {latest, versions, Enum.reverse(changed), Enum.reverse(suppressed), events}
    end)
  end

  defp commit_output(node, outputs, name, spec, acc) do
    if spec.dir == :out and Map.has_key?(outputs, name) do
      apply_output(node, spec.kind, name, Map.fetch!(outputs, name), acc)
    else
      acc
    end
  end

  defp apply_output(node, :latest, name, value, {latest, versions, changed, suppressed, events}) do
    previous = Map.get(latest, name)

    cond do
      is_nil(previous) ->
        version = Map.get(versions, name, 0) + 1

        {Map.put(latest, name, {value, version}), Map.put(versions, name, version),
         [{name, value} | changed], suppressed, events}

      IncrementalPE.equal?(node.mod, name, elem(previous, 0), value) ->
        {latest, versions, changed, [name | suppressed], events}

      true ->
        version = Map.get(versions, name, 0) + 1

        {Map.put(latest, name, {value, version}), Map.put(versions, name, version),
         [{name, value} | changed], suppressed, events}
    end
  end

  defp apply_output(_node, :events, name, value, {latest, versions, changed, suppressed, events}) do
    list = List.wrap(value)
    version = Map.get(versions, name, 0) + 1

    {latest, Map.put(versions, name, version), changed, suppressed, Map.put(events, name, list)}
  end

  defp propagate(engine, from_id, changed_latest, events_out) do
    edges = Graph.outgoing(engine.graph, from_id)

    Enum.reduce(edges, {engine, []}, fn edge, {acc, dirty} ->
      {^from_id, from_port} = edge.from
      {to_id, to_port} = edge.to
      dest = Map.fetch!(acc.nodes, to_id)
      dest_spec = Map.fetch!(dest.ports, to_port)

      ctx = %{
        dest: dest,
        from_id: from_id,
        from_port: from_port,
        to_id: to_id,
        to_port: to_port,
        changed_latest: changed_latest,
        events_out: events_out
      }

      propagate_edge(acc, dirty, dest_spec.kind, ctx)
    end)
    |> then(fn {acc, dirty} -> {acc, Enum.reverse(dirty)} end)
  end

  defp propagate_edge(acc, dirty, :latest, ctx) do
    case Enum.find(ctx.changed_latest, fn {port, _} -> port == ctx.from_port end) do
      nil ->
        {acc, dirty}

      {_, value} ->
        version = get_in(acc.nodes, [ctx.from_id, :out_version, ctx.from_port])

        dest = %{
          ctx.dest
          | latest_in: Map.put(ctx.dest.latest_in, ctx.to_port, {value, version}),
            dirty?: true
        }

        {put_node(acc, ctx.to_id, dest), [ctx.to_id | dirty]}
    end
  end

  defp propagate_edge(acc, dirty, :events, ctx) do
    case Map.get(ctx.events_out, ctx.from_port) do
      list when is_list(list) and list != [] ->
        pending = Map.get(ctx.dest.pending_events, ctx.to_port, [])

        dest = %{
          ctx.dest
          | pending_events: Map.put(ctx.dest.pending_events, ctx.to_port, pending ++ list),
            dirty?: true
        }

        {put_node(acc, ctx.to_id, dest), [ctx.to_id | dirty]}

      _ ->
        {acc, dirty}
    end
  end

  defp input_versions(node) do
    latest = Map.new(node.latest_in, fn {port, {_v, version}} -> {port, version} end)
    events = Map.new(node.event_seq, fn {port, seq} -> {port, seq} end)
    Map.merge(latest, events)
  end

  defp provenance(inputs, node) do
    inputs
    |> Map.keys()
    |> Enum.sort()
    |> Enum.map(fn port -> {port, port_version(node, port)} end)
  end

  defp port_version(node, port) do
    case Map.get(node.ports, port) do
      %{kind: :latest} -> latest_version(node, port)
      %{kind: :events} -> Map.get(node.event_seq, port)
      _ -> nil
    end
  end

  defp latest_version(node, port) do
    case Map.get(node.latest_in, port) do
      {_value, version} -> version
      _ -> nil
    end
  end

  defp emit_telemetry(started, epoch, report) do
    duration = System.monotonic_time() - started

    :telemetry.execute(
      [:ex_systolic, :incremental, :epoch],
      %{
        duration: duration,
        evaluated: length(report.evaluated),
        skipped: report.skipped
      },
      %{epoch: epoch}
    )
  end
end
