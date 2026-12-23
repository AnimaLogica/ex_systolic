defmodule ExSystolic.Backend.LinkOps do
  @moduledoc """
  Shared link-buffer operations used by all backends.

  Centralizes the operations that every backend must perform every tick:

  1. **`advance_links/1`** -- decrement remaining latency on every link.
  2. **`inject_streams/2`** -- push items from external input streams
     into boundary link buffers, deferring values when a target link is
     full.  An unmatched stream raises `ArgumentError`.
  3. **`drain_links/2`** -- read every ready link value once, returning a
     map of `{coord, port} => value` (or `:empty`) and the drained
     link list.
  4. **`write_pe_outputs/2`** -- write PE-produced values into every
     link whose `from` endpoint matches.

  Links are indexed once per operation so tick cost grows with the
  number of links rather than with repeated list scans.  `array.links`
  remains a list.

  ## Determinism

  All operations are pure functions over their inputs.  Link lists keep
  their original order.

  ## Validation

  `validate_links!/1` raises if two links share the same `to` endpoint.
  """

  alias ExSystolic.Link

  @typedoc "A PE coordinate and port, such as `{{0, 0}, :west}`."
  @type stream_key :: {term(), Link.port_name()}
  @typedoc "External values still to be injected, by destination.  One value enters per tick."
  @type input_streams :: %{stream_key() => [term()]}
  @typedoc "Outputs of one tick: `%{coord => %{port => value}}`."
  @type tick_outputs :: %{term() => %{Link.port_name() => term()}}
  @typedoc "Inputs of one tick.  A port with nothing to read holds `:empty`."
  @type inputs_map :: %{stream_key() => term() | :empty}

  @doc """
  Returns `:ok`, or raises `ArgumentError` if two links share a
  destination port.

  ## Examples

      iex> alias ExSystolic.{Backend.LinkOps, Link}
      iex> link = Link.new({:a, :out}, {:c, :in})
      iex> LinkOps.validate_links!([link])
      :ok
      iex> LinkOps.validate_links!([link, Link.new({:b, :out}, {:c, :in})])
      ** (ArgumentError) duplicate destination port {:c, :in}: already connected from {:a, :out}, also from {:b, :out}

  """
  @spec validate_links!([Link.t()]) :: :ok
  def validate_links!(links) do
    _destinations =
      Enum.reduce(links, %{}, fn link, acc ->
        case Map.get(acc, link.to) do
          nil ->
            Map.put(acc, link.to, link.from)

          existing ->
            raise ArgumentError,
                  "duplicate destination port #{inspect(link.to)}: already connected from #{inspect(existing)}, also from #{inspect(link.from)}"
        end
      end)

    :ok
  end

  @doc """
  Advances every link by one tick, decrementing in-flight delays.

  Call this first in every tick.  Without it, a value written by a PE
  never becomes readable.

  ## Examples

      iex> alias ExSystolic.{Backend.LinkOps, Link}
      iex> {:ok, link} = Link.write(Link.new({:a, :out}, {:b, :in}), 7)
      iex> {inputs, _links} = LinkOps.drain_links([link], [{:b, :in}])
      iex> inputs
      %{{:b, :in} => :empty}
      iex> {inputs, _links} = [link] |> LinkOps.advance_links() |> LinkOps.drain_links([{:b, :in}])
      iex> inputs
      %{{:b, :in} => 7}

  """
  @spec advance_links([Link.t()]) :: [Link.t()]
  def advance_links(links), do: Enum.map(links, &Link.tick/1)

  @doc """
  Injects items from `input_streams` into the matching boundary link.

  For each `{coord, port}` key in `input_streams`:

  - If the corresponding link is found and accepts the inject, the
    head of the stream is consumed.  When the stream is exhausted the
    key is removed; otherwise the tail is retained.
  - If the link is full, the entire stream (including the head) is
    deferred to the next tick.
  - If no matching link exists, raises `ArgumentError`.

  Returns `{updated_links, remaining_streams}`.

  ## Examples

      iex> alias ExSystolic.{Backend.LinkOps, Link}
      iex> links = [Link.new({:input, :in}, {:a, :in})]
      iex> {_links, remaining} = LinkOps.inject_streams(links, %{{:a, :in} => [1, 2]})
      iex> remaining
      %{{:a, :in} => [2]}
      iex> LinkOps.inject_streams(links, %{{:b, :in} => [1]})
      ** (ArgumentError) input stream {:b, :in} has no matching link

  """
  @spec inject_streams([Link.t()], input_streams()) :: {[Link.t()], input_streams()}
  def inject_streams(links, input_streams) do
    index = index_by_to(links)

    {links_tuple, remaining} =
      Enum.reduce(input_streams, {List.to_tuple(links), %{}}, fn {key, stream}, {acc, streams} ->
        inject_one(acc, streams, index, key, stream)
      end)

    {Tuple.to_list(links_tuple), remaining}
  end

  defp inject_one(links, streams, _index, _key, []), do: {links, streams}

  defp inject_one(links, streams, index, {coord, port} = key, [val | rest]) do
    case Map.get(index, key) do
      nil ->
        raise ArgumentError,
              "input stream #{inspect({coord, port})} has no matching link"

      idx ->
        inject_into_link(links, streams, idx, key, val, rest)
    end
  end

  defp inject_into_link(links, streams, idx, key, val, rest) do
    case Link.inject(elem(links, idx), val) do
      {:ok, new_link} ->
        new_streams = if rest == [], do: streams, else: Map.put(streams, key, rest)
        {put_elem(links, idx, new_link), new_streams}

      {:error, :full} ->
        {links, Map.put(streams, key, [val | rest])}
    end
  end

  @doc """
  Reads every ready link value once, returning the input map and drained
  links.

  Each `{coord, port}` in `input_ports` is looked up in the link list:

  - If a matching link exists, its head value is read when ready and
    placed in the output map; the link is updated to remove the head.
    A value still in flight yields `:empty`.
  - If no matching link exists, the value is `:empty`.

  Returns `{inputs_map, drained_links}`.  Raises `ArgumentError` if two
  links share a destination port.

  ## Examples

      iex> alias ExSystolic.{Backend.LinkOps, Link}
      iex> links = [Link.new({:input, :in}, {:a, :in})]
      iex> {links, _streams} = LinkOps.inject_streams(links, %{{:a, :in} => [5]})
      iex> {inputs, links} = LinkOps.drain_links(links, [{:a, :in}, {:a, :other}])
      iex> inputs
      %{{:a, :in} => 5, {:a, :other} => :empty}
      iex> links |> LinkOps.drain_links([{:a, :in}]) |> elem(0)
      %{{:a, :in} => :empty}

  """
  @spec drain_links([Link.t()], [stream_key()]) :: {inputs_map(), [Link.t()]}
  def drain_links(links, input_ports) do
    validate_links!(links)
    index = index_by_to(links)

    {inputs, links_tuple} =
      Enum.reduce(input_ports, {%{}, List.to_tuple(links)}, fn key, {acc_inputs, acc_links} ->
        drain_one(acc_inputs, acc_links, index, key)
      end)

    {inputs, Tuple.to_list(links_tuple)}
  end

  defp drain_one(acc_inputs, acc_links, index, key) do
    case Map.get(index, key) do
      nil ->
        {Map.put(acc_inputs, key, :empty), acc_links}

      idx ->
        link = elem(acc_links, idx)
        {val, new_link} = Link.read(link)
        {Map.put(acc_inputs, key, val), put_elem(acc_links, idx, new_link)}
    end
  end

  @doc """
  Writes PE outputs into every link whose `from` endpoint matches.

  For each `{coord, output_port_map}` in `tick_outputs`, every
  `{port, value}` is written to every matching link, so fan-out delivers
  the same value to every destination.

  Outputs with no matching link are dropped (typical for a result port
  with no outgoing link).  Writes that fail because the buffer is full
  are also dropped (back-pressure is not modelled).

  Returns the updated link list.

  ## Examples

      iex> alias ExSystolic.{Backend.LinkOps, Link}
      iex> links = [Link.new({:a, :out}, {:b, :in}), Link.new({:a, :out}, {:c, :in})]
      iex> links = LinkOps.write_pe_outputs(links, %{a: %{out: 7, result: 9}})
      iex> {inputs, _links} =
      ...>   links |> LinkOps.advance_links() |> LinkOps.drain_links([{:b, :in}, {:c, :in}])
      iex> inputs
      %{{:b, :in} => 7, {:c, :in} => 7}

  """
  @spec write_pe_outputs([Link.t()], tick_outputs()) :: [Link.t()]
  def write_pe_outputs(links, tick_outputs) do
    from_index = index_by_from(links)

    links_tuple =
      Enum.reduce(tick_outputs, List.to_tuple(links), fn {coord, outputs}, acc ->
        write_pe_output_set(acc, from_index, coord, outputs)
      end)

    Tuple.to_list(links_tuple)
  end

  defp write_pe_output_set(links, from_index, coord, outputs) do
    Enum.reduce(outputs, links, fn {port, value}, acc ->
      write_to_links(acc, from_index, {coord, port}, value)
    end)
  end

  defp write_to_links(links, from_index, from_key, value) do
    case Map.get(from_index, from_key) do
      nil ->
        links

      indices ->
        Enum.reduce(indices, links, fn idx, acc -> write_one(acc, idx, value) end)
    end
  end

  @doc """
  Groups a drained inputs map by coordinate.

  Returns `%{coord => %{port => value}}`.

  ## Examples

      iex> ExSystolic.Backend.LinkOps.group_inputs(%{{:a, :x} => 1, {:a, :y} => :empty, {:b, :x} => 2})
      %{a: %{x: 1, y: :empty}, b: %{x: 2}}

  """
  @spec group_inputs(inputs_map()) :: %{term() => %{Link.port_name() => term() | :empty}}
  def group_inputs(inputs_map) do
    Enum.reduce(inputs_map, %{}, fn {{coord, port}, val}, acc ->
      Map.update(acc, coord, %{port => val}, &Map.put(&1, port, val))
    end)
  end

  defp write_one(links, idx, value) do
    case Link.write(elem(links, idx), value) do
      {:ok, new_link} -> put_elem(links, idx, new_link)
      {:error, :full} -> links
    end
  end

  defp index_by_to(links) do
    links
    |> Enum.with_index()
    |> Map.new(fn {link, idx} -> {link.to, idx} end)
  end

  defp index_by_from(links) do
    Enum.reduce(Enum.with_index(links), %{}, fn {link, idx}, acc ->
      Map.update(acc, link.from, [idx], &[idx | &1])
    end)
    |> Map.new(fn {from, indices} -> {from, Enum.reverse(indices)} end)
  end
end
