defmodule ExSystolic.Array do
  @moduledoc """
  A systolic array: a space of processing elements connected by links.

  The Array module provides the user-facing API for building and running
  systolic computations.  It composes Space, Link, PE, and Clock into a
  single coherent data structure.

  ## Construction

      array =
        Array.new(rows: 3, cols: 3)
        |> Array.fill(MyPE)
        |> Array.connect(:west_to_east)
        |> Array.connect(:north_to_south)
        |> Array.input(:west, [{{0,0}, [1,2,3]}, {{1,0}, [4,5,6]}])
        |> Array.input(:north, [{{0,0}, [7,8]}, {{0,1}, [9,10]}])

  ## Execution

      result = Clock.run(array, ticks: 10)

  ## Pluggable space

  By default, arrays use `ExSystolic.Space.Grid2D` as their spatial
  model.  You can supply a custom space module:

      Array.new(space: {MySpace, key: value})

  The space module must implement `ExSystolic.Space`.  Coordinates are
  enumerated from `Space.coords/1`.  `array.grid` is `nil` for non-grid
  spaces.

  ## Data structure

  The array is an `%ExSystolic.Array{}` struct with these fields:

  - `:space`     -- `{module, opts}` tuple defining the spatial model
  - `:grid`      -- the coordinate grid for Grid2D, otherwise `nil`
  - `:pes`       -- map of coord => {module, state}
  - `:links`     -- list of Link structs
  - `:tick`      -- current tick counter
  - `:trace`     -- trace data
  - `:trace_enabled` -- whether tracing is active
  - `:input_streams` -- pending external input streams
  """

  alias ExSystolic.Backend.LinkOps
  alias ExSystolic.{Grid, Link, Space, Space.Grid2D, Trace}

  @type space_spec :: {module(), term()}

  defstruct space: nil,
            grid: nil,
            pes: %{},
            links: [],
            tick: 0,
            trace: Trace.new(),
            trace_enabled: false,
            input_streams: %{}

  @type t :: %__MODULE__{
          space: space_spec(),
          grid: Grid.t() | nil,
          pes: %{Space.coord() => {module(), ExSystolic.PE.state()}},
          links: [Link.t()],
          tick: non_neg_integer(),
          trace: Trace.t(),
          trace_enabled: boolean(),
          input_streams: %{{Space.coord(), Link.port_name()} => [term()]}
        }

  @doc """
  Creates a new empty array.

  Accepts either `rows:` / `cols:` (backward compatible) or `space:`
  for a custom spatial model.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 2, cols: 3)
      iex> array.grid.rows
      2
      iex> array.tick
      0
      iex> elem(array.space, 0)
      ExSystolic.Space.Grid2D

      iex> array = ExSystolic.Array.new(space: {ExSystolic.Space.Grid2D, rows: 2, cols: 3})
      iex> array.grid.rows
      2

  """
  @spec new(keyword()) :: t()
  def new(opts) do
    {space_mod, space_opts} = resolve_space(opts)
    grid = grid_for(space_mod, space_opts)

    %__MODULE__{
      space: {space_mod, space_opts},
      grid: grid,
      pes: %{},
      links: [],
      tick: 0,
      trace: Trace.new(),
      trace_enabled: false,
      input_streams: %{}
    }
  end

  defp resolve_space(opts) do
    case Keyword.get(opts, :space) do
      nil ->
        rows = Keyword.fetch!(opts, :rows)
        cols = Keyword.fetch!(opts, :cols)
        {Grid2D, [rows: rows, cols: cols]}

      {mod, space_opts} ->
        {mod, space_opts}
    end
  end

  defp grid_for(Grid2D, space_opts) do
    Grid.rect(rows: Keyword.fetch!(space_opts, :rows), cols: Keyword.fetch!(space_opts, :cols))
  end

  defp grid_for(_mod, _space_opts), do: nil

  defp space_coords(%{space: {space_mod, space_opts}}), do: space_mod.coords(space_opts)

  @doc """
  Fills every space coordinate with the given PE module.

  Each PE is initialized via its `init/1` callback with an empty option
  list.  The default accumulator for MAC is 0.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 2, cols: 2) |> ExSystolic.Array.fill(ExSystolic.PE.MAC)
      iex> map_size(array.pes)
      4
      iex> elem(array.pes[{0,0}], 0)
      ExSystolic.PE.MAC

  """
  @spec fill(t(), module()) :: t()
  def fill(array, pe_module) do
    fill(array, pe_module, %{})
  end

  @doc """
  Fills every space coordinate with the given PE module and per-PE options.

  `pe_opts` is a map of coord => keyword().  PEs not in the map get
  default init options `[]`.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 1, cols: 1)
      iex> array = ExSystolic.Array.fill(array, ExSystolic.PE.MAC, %{{0,0} => [acc: 100]})
      iex> elem(array.pes[{0,0}], 1)
      100

  """
  @spec fill(t(), module(), %{Space.coord() => keyword()}) :: t()
  def fill(%{pes: pes} = array, pe_module, pe_opts) do
    new_pes =
      for coord <- space_coords(array), into: pes do
        opts = Map.get(pe_opts, coord, [])
        {coord, {pe_module, pe_module.init(opts)}}
      end

    %{array | pes: new_pes}
  end

  @doc """
  Assigns a PE module and options to one coordinate.

  Unlike `fill/2` and `fill/3`, this can place a different module on
  each node.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 1, cols: 1)
      iex> array = ExSystolic.Array.put_pe(array, {0, 0}, ExSystolic.PE.MAC, acc: 5)
      iex> array.pes[{0, 0}]
      {ExSystolic.PE.MAC, 5}

  """
  @spec put_pe(t(), Space.coord(), module(), keyword()) :: t()
  def put_pe(%{pes: pes} = array, coord, pe_module, opts \\ []) do
    coords = space_coords(array)

    unless coord in coords do
      raise ArgumentError, "unknown coordinate #{inspect(coord)} for this space"
    end

    %{array | pes: Map.put(pes, coord, {pe_module, pe_module.init(opts)})}
  end

  @doc """
  Connects PEs along the specified axis.

  Delegates to the array's Space module to produce both internal
  (PE-to-PE) and boundary (external-input-to-PE) links for the given
  direction.  The set of valid directions is space-specific; Grid2D
  supports `:west_to_east` and `:north_to_south`.

  Raises `ArgumentError` if the new links would give any destination
  port more than one incoming link.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 2, cols: 2) |> ExSystolic.Array.fill(ExSystolic.PE.MAC)
      iex> array = ExSystolic.Array.connect(array, :west_to_east)
      iex> length(array.links)
      4

  """
  @spec connect(t(), atom()) :: t()
  def connect(%{space: {space_mod, space_opts}, links: links} = array, direction) do
    new_links = space_mod.links(space_opts, direction)
    combined = links ++ new_links
    LinkOps.validate_links!(combined)
    %{array | links: combined}
  end

  @doc """
  Materializes all links for the array using its Space module.

  If the space exports `all_links/1`, that callback is used.  Otherwise
  links are created from `neighbors/2`, which works only for compass
  ports: `:east` leads to `:west`, `:north` to `:south`, and the reverse.

  Raises `ArgumentError` if:

  - a space without `all_links/1` has a neighbor on any other port,
    because `neighbors/2` does not say which port it leads to
  - a destination port would have more than one link
  - an `ExSystolic.Space.Graph` is invalid

  This is an alternative to calling `connect/2` for each direction
  individually -- useful for custom spaces where directions are not
  known in advance.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 2, cols: 2) |> ExSystolic.Array.fill(ExSystolic.PE.MAC)
      iex> array = ExSystolic.Array.materialize_links(array)
      iex> length(array.links)
      8

  """
  @spec materialize_links(t()) :: t()
  def materialize_links(%{space: {space_mod, space_opts}, links: links} = array) do
    new_links =
      if Code.ensure_loaded?(space_mod) and function_exported?(space_mod, :all_links, 1) do
        space_mod.all_links(space_opts)
      else
        neighbor_links(space_mod, space_opts)
      end

    combined = links ++ new_links
    LinkOps.validate_links!(combined)
    %{array | links: combined}
  end

  defp neighbor_links(space_mod, space_opts) do
    coords = space_mod.coords(space_opts)

    for coord <- coords,
        neighbors = space_mod.neighbors(coord, space_opts),
        {port, neighbor} <- neighbors,
        dest <- List.wrap(neighbor),
        dest != nil do
      Link.new({coord, port}, {dest, peer_port!(space_mod, port)})
    end
  end

  defp peer_port!(_space_mod, :east), do: :west
  defp peer_port!(_space_mod, :west), do: :east
  defp peer_port!(_space_mod, :north), do: :south
  defp peer_port!(_space_mod, :south), do: :north

  defp peer_port!(space_mod, port) do
    raise ArgumentError,
          "cannot tell which port #{inspect(port)} leads to; " <>
            "implement all_links/1 in #{inspect(space_mod)}"
  end

  @doc """
  Attaches external input streams to the array.

  `port` is a port name for the PE port the stream enters through.
  Common values are `:west` and `:north` for Grid2D arrays, but any
  atom or `{atom, term}` port is accepted.

  `stream_specs` is a list of `{coord, values}` where `values` is
  a list of items to inject one per tick into the PE at `coord`
  through `port`.

  Calling `input/3` for the same `{coord, port}` more than once raises
  `ArgumentError` -- duplicates are rejected to prevent silent data loss.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 2, cols: 2) |> ExSystolic.Array.fill(ExSystolic.PE.MAC)
      iex> array = ExSystolic.Array.connect(array, :west_to_east)
      iex> array = ExSystolic.Array.connect(array, :north_to_south)
      iex> array = ExSystolic.Array.input(array, :west, [{{0,0}, [1,2,3]}])
      iex> map_size(array.input_streams)
      1

  """
  @spec input(t(), Link.port_name(), [{Space.coord(), [term()]}]) :: t()
  def input(%{input_streams: streams} = array, port, stream_specs) do
    new_streams =
      Enum.reduce(stream_specs, streams, fn {coord, values}, acc ->
        key = {coord, port}

        if Map.has_key?(acc, key) do
          raise ArgumentError,
                "duplicate input stream for #{inspect(key)}; call Array.input/3 once per coord/port"
        end

        Map.put(acc, key, values)
      end)

    %{array | input_streams: new_streams}
  end

  @doc """
  Turns trace recording on or off.

  - `true` -- record every PE at every tick.  The trace grows for as long as
    the array runs.
  - `{:bounded, n}` -- keep only the newest `n` events.  Each PE records one
    event in a tick, so use `n = PEs * ticks` to keep whole ticks.
  - `false` -- stop recording.  Events already recorded are kept.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 1, cols: 1) |> ExSystolic.Array.trace(true)
      iex> array.trace_enabled
      true
      iex> ExSystolic.Array.trace(array, {:bounded, 100}).trace.limit
      100

  """
  @spec trace(t(), boolean() | {:bounded, pos_integer()}) :: t()
  def trace(array, false), do: %{array | trace_enabled: false}
  def trace(array, true), do: enable_trace(array, :infinity)
  def trace(array, {:bounded, limit}) when is_integer(limit), do: enable_trace(array, limit)

  def trace(_array, other) do
    raise ArgumentError, "unknown trace mode #{inspect(other)}"
  end

  defp enable_trace(array, limit) do
    %{array | trace_enabled: true, trace: Trace.limit(array.trace, limit)}
  end

  @doc """
  Extracts the result matrix from the array's PE states.

  Returns a list of lists (row-major) suitable for matrix operations.
  Each entry is the PE state at that coordinate.

  This function is **Grid2D-specific**: it relies on the array having
  rectangular `{row, col}` coordinates.  For arrays built on a custom
  `ExSystolic.Space`, use `result_map/1` instead.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 2, cols: 2) |> ExSystolic.Array.fill(ExSystolic.PE.MAC)
      iex> ExSystolic.Array.result_matrix(array)
      [[0, 0], [0, 0]]

  """
  @spec result_matrix(t()) :: [[term()]]
  def result_matrix(%{space: {Grid2D, _opts}, grid: grid, pes: pes}) do
    for r <- 0..(grid.rows - 1)//1 do
      for c <- 0..(grid.cols - 1)//1 do
        cell_state(pes, {r, c})
      end
    end
  end

  def result_matrix(%{space: {space_mod, _}}) do
    raise ArgumentError,
          "result_matrix/1 is Grid2D-only; got space #{inspect(space_mod)}. Use result_map/1 instead."
  end

  @doc """
  Returns a map of `coord => state` for every PE.

  Works for any Space implementation, not just Grid2D.

  ## Examples

      iex> array = ExSystolic.Array.new(rows: 2, cols: 2) |> ExSystolic.Array.fill(ExSystolic.PE.MAC)
      iex> ExSystolic.Array.result_map(array)
      %{{0, 0} => 0, {0, 1} => 0, {1, 0} => 0, {1, 1} => 0}

  """
  @spec result_map(t()) :: %{Space.coord() => term()}
  def result_map(%{pes: pes}) do
    for {coord, {_mod, state}} <- pes, into: %{}, do: {coord, state}
  end

  defp cell_state(pes, coord) do
    case Map.get(pes, coord) do
      {_mod, state} -> state
      nil -> nil
    end
  end
end
