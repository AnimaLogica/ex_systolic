defmodule ExSystolic.Examples.Finance.PE.Position do
  @moduledoc false
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.Position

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
    trades = Map.get(inputs, :trades, [])
    settlements = Map.get(inputs, :settlements, [])

    case Position.apply_events(state, trades, settlements) do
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
  def compare(:holding, a, b), do: a == b
  def compare(_port, a, b), do: ExSystolic.Examples.Finance.Money.eq?(a, b)
end

defmodule ExSystolic.Examples.Finance.PE.Lifecycle do
  @moduledoc false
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
    Enum.reduce_while(events, {:ok, []}, fn event, {:ok, acc} ->
      case Lifecycle.settle(event, strike) do
        {:ok, settlement} -> {:cont, {:ok, acc ++ [settlement]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, settlements} -> {:ok, strike, %{settlements: settlements}}
      {:error, reason} -> {:error, reason}
    end
  end
end

defmodule ExSystolic.Examples.Finance.PE.Valuation do
  @moduledoc false
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.Valuation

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
    value = Valuation.market_value(Map.get(inputs, :holding), Map.get(inputs, :price))
    {:ok, value, %{market_value: value}}
  end

  @impl true
  def compare(_port, a, b), do: ExSystolic.Examples.Finance.Money.eq?(a, b)
end

defmodule ExSystolic.Examples.Finance.PE.Realized do
  @moduledoc false
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.PnL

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
  def compare(_port, a, b), do: ExSystolic.Examples.Finance.Money.eq?(a, b)
end

defmodule ExSystolic.Examples.Finance.PE.Unrealized do
  @moduledoc false
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.PnL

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
  def compare(_port, a, b), do: ExSystolic.Examples.Finance.Money.eq?(a, b)
end

defmodule ExSystolic.Examples.Finance.PE.Portfolio do
  @moduledoc false
  @behaviour ExSystolic.IncrementalPE

  alias ExSystolic.Examples.Finance.PnL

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
        {id, Map.get(inputs, {:realized, id}), Map.get(inputs, {:unrealized, id})}
      end)

    result = PnL.aggregate(rows)
    {:ok, instruments, result}
  end

  @impl true
  def compare(_port, a, b), do: ExSystolic.Examples.Finance.Money.eq?(a, b)
end
