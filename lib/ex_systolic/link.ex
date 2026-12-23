defmodule ExSystolic.Link do
  @moduledoc """
  A directed communication channel between two processing-element ports.

  Each link models a FIFO buffer with configurable latency and capacity.
  A value written by a PE at tick T becomes readable at tick T + latency.
  External input injected at the start of tick T is readable at tick
  T + latency - 1, so a latency-1 boundary link delivers the value on
  the same tick it was injected.

  ## Mental model

  Think of a link as a pipeline: values enter one end and exit the other
  after a fixed number of clock ticks.  The `buffer` field holds a
  `:queue` of `{value, delay}` pairs.  `delay` counts remaining ticks
  before the value may be read.  `Link.tick/1` decrements every delay.

  Capacity must be at least the latency and defaults to the latency.

  ## Reserved values

  The atom `:empty` is **reserved** to denote "no value present" when a
  link buffer is drained.  PEs receiving `:empty` on an input port should
  treat it as "no input this tick".  Do not write `:empty` as a payload
  value into a link, or use it as a meaningful PE state symbol -- it
  will collide with the empty-buffer signal.

  ## Determinism guarantee

  Links are purely functional data structures.  Every operation returns a
  new link struct; nothing is mutated.  Two links with identical fields
  always produce identical behaviour, which makes execution fully
  deterministic.
  """

  alias ExSystolic.Space

  @type coord :: Space.coord()
  @type port_name :: Space.port_name()
  @type endpoint :: {coord(), port_name()}

  @type t :: %__MODULE__{
          from: endpoint(),
          to: endpoint(),
          latency: pos_integer(),
          capacity: pos_integer(),
          buffer: :queue.queue()
        }

  @enforce_keys [:from, :to]
  defstruct [:from, :to, latency: 1, capacity: 1, buffer: :queue.new()]

  @doc """
  Creates a new link between two endpoints.

  Capacity defaults to the latency.  Capacity smaller than latency is
  rejected.

  ## Examples

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west})
      iex> link.from
      {{0, 0}, :east}
      iex> link.to
      {{1, 0}, :west}
      iex> link.latency
      1
      iex> link.capacity
      1

      iex> link = ExSystolic.Link.new({:a, :out}, {:b, :in}, latency: 3)
      iex> {link.latency, link.capacity}
      {3, 3}

  """
  @spec new(endpoint(), endpoint(), keyword()) :: t()
  def new(from, to, opts \\ []) do
    latency = Keyword.get(opts, :latency, 1)
    capacity = Keyword.get(opts, :capacity, latency)

    validate_latency!(latency)
    validate_capacity!(capacity, latency)

    %__MODULE__{
      from: from,
      to: to,
      latency: latency,
      capacity: capacity,
      buffer: :queue.new()
    }
  end

  defp validate_latency!(latency) when is_integer(latency) and latency >= 1, do: :ok

  defp validate_latency!(latency) do
    raise ArgumentError, "latency must be a positive integer, got #{inspect(latency)}"
  end

  defp validate_capacity!(capacity, latency)
       when is_integer(capacity) and capacity >= latency,
       do: :ok

  defp validate_capacity!(capacity, latency) do
    raise ArgumentError,
          "capacity must be an integer >= latency (#{latency}), got #{inspect(capacity)}"
  end

  @doc """
  Writes a PE-produced value into the link.

  The value becomes readable after `latency` ticks of `tick/1`.
  Returns `{:ok, link}` when the buffer has room, or `{:error, :full}`
  when the buffer already contains `capacity` items.

  ## Examples

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west})
      iex> {:ok, link2} = ExSystolic.Link.write(link, 42)
      iex> {val, _link3} = link2 |> ExSystolic.Link.tick() |> ExSystolic.Link.read()
      iex> val
      42

  """
  @spec write(t(), term()) :: {:ok, t()} | {:error, :full}
  def write(%__MODULE__{} = link, value) do
    enqueue(link, value, link.latency)
  end

  @doc """
  Injects an external input into a boundary link.

  The value becomes readable after `latency - 1` ticks of `tick/1`.
  On a latency-1 link the value is readable immediately, matching the
  inject-then-drain order of a clock tick.

  ## Examples

      iex> link = ExSystolic.Link.new({{-1,0}, :east}, {{0,0}, :west})
      iex> {:ok, link2} = ExSystolic.Link.inject(link, 7)
      iex> {val, _} = ExSystolic.Link.read(link2)
      iex> val
      7

  """
  @spec inject(t(), term()) :: {:ok, t()} | {:error, :full}
  def inject(%__MODULE__{} = link, value) do
    enqueue(link, value, link.latency - 1)
  end

  defp enqueue(%__MODULE__{buffer: buf, capacity: cap} = link, value, delay) do
    if :queue.len(buf) >= cap do
      {:error, :full}
    else
      {:ok, %{link | buffer: :queue.in({value, delay}, buf)}}
    end
  end

  @doc """
  Reads and removes the oldest ready value from the link buffer (FIFO).

  Returns `{value, link}` when the head value has delay 0, or
  `{:empty, link}` when the buffer is empty or the head is still in
  flight.

  Note: the atom `:empty` is **reserved** as the empty-buffer marker -- do
  not write it as a payload value.  See the module documentation for
  details.

  ## Examples

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west})
      iex> {:ok, link2} = ExSystolic.Link.write(link, 99)
      iex> {val, _link3} = link2 |> ExSystolic.Link.tick() |> ExSystolic.Link.read()
      iex> val
      99

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west})
      iex> {result, _link} = ExSystolic.Link.read(link)
      iex> result
      :empty

  """
  @spec read(t()) :: {term() | :empty, t()}
  def read(%__MODULE__{buffer: buf} = link) do
    case :queue.peek(buf) do
      {:value, {val, 0}} ->
        {{:value, _}, new_buf} = :queue.out(buf)
        {val, %{link | buffer: new_buf}}

      {:value, {_val, _delay}} ->
        {:empty, link}

      :empty ->
        {:empty, link}
    end
  end

  @doc """
  Peeks at the oldest ready value without removing it.

  ## Examples

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west})
      iex> {:ok, link2} = ExSystolic.Link.write(link, 7)
      iex> ExSystolic.Link.peek(ExSystolic.Link.tick(link2))
      {:ok, 7}

  """
  @spec peek(t()) :: {:ok, term()} | :empty
  def peek(%__MODULE__{buffer: buf}) do
    case :queue.peek(buf) do
      {:value, {val, 0}} -> {:ok, val}
      {:value, {_val, _delay}} -> :empty
      :empty -> :empty
    end
  end

  @doc """
  Returns the number of items currently in the buffer, including values
  still in flight.

  ## Examples

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west}, capacity: 3)
      iex> ExSystolic.Link.size(link)
      0
      iex> {:ok, link2} = ExSystolic.Link.write(link, 1)
      iex> {:ok, link3} = ExSystolic.Link.write(link2, 2)
      iex> ExSystolic.Link.size(link3)
      2

  """
  @spec size(t()) :: non_neg_integer()
  def size(%__MODULE__{buffer: buf}), do: :queue.len(buf)

  @doc """
  Returns whether the link buffer is empty.

  ## Examples

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west})
      iex> ExSystolic.Link.empty?(link)
      true

  """
  @spec empty?(t()) :: boolean()
  def empty?(%__MODULE__{buffer: buf}), do: :queue.is_empty(buf)

  @doc """
  Advances the link by one tick: decrements the remaining delay of every
  buffered value.

  With latency=1, a PE write at tick T has delay 1 and becomes readable
  after one `tick/1`.  External inject on a latency-1 link has delay 0
  and is readable immediately.

  ## Examples

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west})
      iex> ExSystolic.Link.tick(link) == link
      true

      iex> link = ExSystolic.Link.new({{0,0}, :east}, {{1,0}, :west})
      iex> {:ok, link2} = ExSystolic.Link.write(link, 42)
      iex> ExSystolic.Link.size(ExSystolic.Link.tick(link2))
      1
      iex> ExSystolic.Link.peek(link2)
      :empty
      iex> ExSystolic.Link.peek(ExSystolic.Link.tick(link2))
      {:ok, 42}

  """
  @spec tick(t()) :: t()
  def tick(%__MODULE__{buffer: buf} = link) do
    if :queue.is_empty(buf) do
      link
    else
      %{link | buffer: :queue.filtermap(&{true, advance(&1)}, buf)}
    end
  end

  defp advance({value, delay}), do: {value, max(delay - 1, 0)}
end
