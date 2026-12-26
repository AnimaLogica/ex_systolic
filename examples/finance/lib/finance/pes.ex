defmodule ExSystolic.Examples.Finance.PE.Position do
  @moduledoc """
  Keeps the position of one instrument.  It is the only node that holds
  quantity and cost.

  Option: `:multiplier`, default 1.

  | Port | Direction | Kind | Value |
  | --- | --- | --- | --- |
  | `:trades` | in | events | See `Position.apply_trade/2` |
  | `:settlements` | in | events | From `Lifecycle` |
  | `:holding` | out | latest | `:quantity`, `:multiplier` and `:settled?` |
  | `:cost_basis`, `:proceeds`, `:cost_released` | out | latest | Money |

  Any error of `ExSystolic.Examples.Finance.Position` abandons the epoch.
  """
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.{Money, Position}

  @impl true
  def init(opts), do: Position.new(opts)

  @impl true
  def ports do
    [
      %{name: :trades, dir: :in, kind: :events, required: false},
      %{name: :settlements, dir: :in, kind: :events, required: false},
      %{name: :holding, dir: :out, kind: :latest},
      %{name: :cost_basis, dir: :out, kind: :latest},
      %{name: :proceeds, dir: :out, kind: :latest},
      %{name: :cost_released, dir: :out, kind: :latest}
    ]
  end

  @impl true
  def update(state, inputs, _ctx) do
    case Position.apply_events(state, inputs.trades, inputs.settlements) do
      {:ok, next} ->
        {:ok, next,
         %{
           holding: %{
             quantity: next.quantity,
             multiplier: next.multiplier,
             settled?: next.settled?
           },
           cost_basis: next.cost_basis,
           proceeds: next.proceeds,
           cost_released: next.cost_released
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def compare(:holding, a, b) do
    a.settled? == b.settled? and Money.eq?(a.quantity, b.quantity) and
      Money.eq?(a.multiplier, b.multiplier)
  end

  def compare(_port, a, b), do: Money.eq?(a, b)
end

defmodule ExSystolic.Examples.Finance.PE.Lifecycle do
  @moduledoc """
  Turns expiries of one option into settlements.

  Option: `:strike`, required.  It is also the state.

  | Port | Direction | Kind | Value |
  | --- | --- | --- | --- |
  | `:expiry` | in | events | `:settlement_price` and an optional `:id` |
  | `:settlements` | out | events | See `Lifecycle.settle/2` |
  """
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.Lifecycle

  # The state is the strike.
  @impl true
  def init(opts), do: Keyword.fetch!(opts, :strike)

  @impl true
  def ports do
    [
      %{name: :expiry, dir: :in, kind: :events, required: true},
      %{name: :settlements, dir: :out, kind: :events}
    ]
  end

  @impl true
  def update(strike, %{expiry: events}, _ctx) do
    results = Enum.map(events, &Lifecycle.settle(&1, strike))

    with nil <- Enum.find(results, &match?({:error, _reason}, &1)) do
      {:ok, strike, %{settlements: Enum.map(results, fn {:ok, settlement} -> settlement end)}}
    end
  end
end

defmodule ExSystolic.Examples.Finance.PE.Valuation do
  @moduledoc """
  Values the holding of one instrument.

  | Port | Direction | Kind | Value |
  | --- | --- | --- | --- |
  | `:holding` | in | latest | From `Position` |
  | `:price` | in | latest, optional | Money for one share |
  | `:market_value` | out | latest | Money or `:unpriced` |
  """
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.{Money, Valuation}

  @impl true
  def init(_opts), do: nil

  @impl true
  def ports do
    [
      %{name: :holding, dir: :in, kind: :latest, required: true},
      %{name: :price, dir: :in, kind: :latest, required: false},
      %{name: :market_value, dir: :out, kind: :latest}
    ]
  end

  @impl true
  def update(_state, inputs, _ctx) do
    value = Valuation.market_value(inputs.holding, Map.get(inputs, :price))
    {:ok, value, %{market_value: value}}
  end

  @impl true
  def compare(_port, a, b), do: Money.eq?(a, b)
end

defmodule ExSystolic.Examples.Finance.PE.Realized do
  @moduledoc """
  Calculates realized P&L for one instrument.

  | Port | Direction | Kind | Value |
  | --- | --- | --- | --- |
  | `:proceeds`, `:cost_released` | in | latest | Money, from `Position` |
  | `:realized` | out | latest | Money |
  """
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.{Money, PnL}

  @impl true
  def init(_opts), do: nil

  @impl true
  def ports do
    [
      %{name: :proceeds, dir: :in, kind: :latest, required: true},
      %{name: :cost_released, dir: :in, kind: :latest, required: true},
      %{name: :realized, dir: :out, kind: :latest}
    ]
  end

  @impl true
  def update(_state, inputs, _ctx) do
    value = PnL.realized(inputs.proceeds, inputs.cost_released)
    {:ok, value, %{realized: value}}
  end

  @impl true
  def compare(_port, a, b), do: Money.eq?(a, b)
end

defmodule ExSystolic.Examples.Finance.PE.Unrealized do
  @moduledoc """
  Calculates unrealized P&L for one instrument.

  | Port | Direction | Kind | Value |
  | --- | --- | --- | --- |
  | `:cost_basis` | in | latest | Money, from `Position` |
  | `:market_value` | in | latest | Money or `:unpriced` |
  | `:unrealized` | out | latest | Money or `:unpriced` |
  """
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.{Money, PnL}

  @impl true
  def init(_opts), do: nil

  @impl true
  def ports do
    [
      %{name: :cost_basis, dir: :in, kind: :latest, required: true},
      %{name: :market_value, dir: :in, kind: :latest, required: true},
      %{name: :unrealized, dir: :out, kind: :latest}
    ]
  end

  @impl true
  def update(_state, inputs, _ctx) do
    value = PnL.unrealized(inputs.cost_basis, inputs.market_value)
    {:ok, value, %{unrealized: value}}
  end

  @impl true
  def compare(_port, a, b), do: Money.eq?(a, b)
end

defmodule ExSystolic.Examples.Finance.PE.Portfolio do
  @moduledoc """
  Adds up P&L over every instrument.

  Option: `:instruments`, the list of instrument IDs, required.

  | Port | Direction | Kind | Value |
  | --- | --- | --- | --- |
  | `{:realized, id}` | in | latest, optional | Money |
  | `{:unrealized, id}` | in | latest, optional | Money or `:unpriced` |
  | `:realized` | out | latest | Money |
  | `:unrealized`, `:total` | out | latest | Money or `:incomplete` |
  | `:unpriced` | out | latest | List of instrument IDs |

  The inputs are optional because an instrument that has never traded sends
  nothing.  It counts as 0.
  """
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.{Money, PnL}

  @impl true
  def init(opts), do: Keyword.fetch!(opts, :instruments)

  @impl true
  def ports(opts) do
    instruments = Keyword.fetch!(opts, :instruments)

    inputs =
      Enum.flat_map(instruments, fn id ->
        [
          %{name: {:realized, id}, dir: :in, kind: :latest, required: false},
          %{name: {:unrealized, id}, dir: :in, kind: :latest, required: false}
        ]
      end)

    inputs ++
      [
        %{name: :realized, dir: :out, kind: :latest},
        %{name: :unrealized, dir: :out, kind: :latest},
        %{name: :total, dir: :out, kind: :latest},
        %{name: :unpriced, dir: :out, kind: :latest}
      ]
  end

  @impl true
  def update(instruments, inputs, _ctx) do
    rows =
      Enum.map(instruments, fn id ->
        {id, Map.get(inputs, {:realized, id}, Money.zero()),
         Map.get(inputs, {:unrealized, id}, Money.zero())}
      end)

    result = PnL.aggregate(rows)
    {:ok, instruments, result}
  end

  @impl true
  def compare(_port, a, b), do: Money.eq?(a, b)
end
