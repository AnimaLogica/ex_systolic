defmodule ExSystolic.Space do
  @moduledoc """
  Behaviour defining the spatial model of a systolic array.

  A Space is responsible for four things:

  1. **Coordinate validation** -- is a given term a valid coordinate in
     this space?
  2. **Neighbour relationships** -- given a coordinate, what are its
     neighbours and which port connects to each?
  3. **Port definitions** -- which named ports does a coordinate expose?
  4. **Link topology** -- given a direction, produce the full set of
     internal and boundary links.

  An optional `all_links/1` callback returns every link for the space in
  one call.  `Array.materialize_links/1` uses it when the space exports
  it.

  ## Design intent

  The Space abstraction separates *where things are* from *what they
  do*.  The PE behaviour, Clock, Link, and Trace modules remain
  completely unaware of the space.  Only the Array module consults the
  space when constructing links or enumerating coordinates.

  This means you can introduce a graph topology, a hierarchical layout,
  or a vector space without touching execution logic.

  ## Implementing a custom space

  Any module that implements the callbacks below can serve as a
  space.  The `opts` argument lets the same module serve multiple
  configurations (e.g. different grid sizes).

      defmodule MyGraphSpace do
        @behaviour ExSystolic.Space

        @impl true
        def normalize({node_id, _} = coord), do: {:ok, coord}

        @impl true
        def neighbors(coord, adjacency) do
          Map.get(adjacency, coord, %{})
        end

        @impl true
        def ports(_coord, _opts), do: [:in, :out]

        @impl true
        def coords(adjacency), do: Map.keys(adjacency)

        @impl true
        def links(_adjacency, _direction), do: []
      end
  """

  @type coord :: term()
  @type port_name :: atom() | {atom(), term()}
  @type neighbor :: coord() | [coord()] | nil

  @doc """
  Validates and normalizes a coordinate term.

  Returns `{:ok, coord}` if the term is a valid coordinate in this
  space, or `{:error, reason}` otherwise.  Normalization may transform
  the term into a canonical form.
  """
  @callback normalize(term()) :: {:ok, coord()} | {:error, term()}

  @doc """
  Returns the neighbours of a coordinate as a map of `port => neighbour`.

  The shape and meaning of `opts` is defined by the concrete space
  implementation (for example, `rows:` / `cols:` for a rectangular
  grid, or an adjacency map for a graph space).

  A neighbour may be a single coordinate, a list of coordinates (fan-out),
  or `nil` when the port has no neighbour.
  """
  @callback neighbors(coord(), opts :: term()) :: %{optional(port_name()) => neighbor()}

  @doc """
  Returns the list of port names that a coordinate exposes.

  The `opts` parameter is the same configuration that was passed when
  constructing the array's space (for example, grid dimensions).  It is
  provided so implementations can vary the available ports with the
  configuration if needed.

  This determines which input/output ports the PE at that coordinate
  will use.
  """
  @callback ports(coord(), opts :: term()) :: [port_name()]

  @doc """
  Returns all valid coordinates for a particular space configuration.

  The meaning and shape of `opts` is implementation-defined, but should
  match what is accepted by `neighbors/2` and `ports/2`.

  Enumeration order must be deterministic.
  """
  @callback coords(opts :: term()) :: [coord()]

  @doc """
  Returns the list of `Link.t()` for a given direction.

  Includes both **internal links** (PE-to-PE) and **boundary links**
  (external-input-to-PE).  The direction atom is space-specific
  (e.g. `:west_to_east` for Grid2D).  Each space module defines the
  set of valid direction atoms and the resulting link topology.

  Return an empty list if the direction is not recognized.
  """
  @callback links(opts :: term(), direction :: atom()) :: [ExSystolic.Link.t()]

  @doc """
  Returns every link for this space configuration.

  Optional.  When present, `Array.materialize_links/1` uses this
  callback instead of walking `neighbors/2`.  A space with ports other
  than `:north`, `:south`, `:east` and `:west` must implement it to use
  `Array.materialize_links/1`.
  """
  @callback all_links(opts :: term()) :: [ExSystolic.Link.t()]

  @optional_callbacks all_links: 1
end
