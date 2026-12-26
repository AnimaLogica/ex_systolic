defmodule ExSystolic.Examples.Finance do
  @moduledoc """
  Financial positions and P&L example built on public ExSystolic APIs.

  Conventions: average cost, long positions only, one currency, no
  commissions.  This is not an accounting framework.

  | Module | Purpose |
  | --- | --- |
  | `ExSystolic.Examples.Finance.Book` | Builds the graph and its updates |
  | `ExSystolic.Examples.Finance.Position` | Applies trades and settlements |
  | `ExSystolic.Examples.Finance.Lifecycle` | Turns an expiry into a settlement |
  | `ExSystolic.Examples.Finance.Valuation` | Calculates market value |
  | `ExSystolic.Examples.Finance.PnL` | Calculates and adds up P&L |
  | `ExSystolic.Examples.Finance.Money` | Decimal helpers |

  These are pure functions.  The `ExSystolic.Examples.Finance.PE` modules
  connect them to the incremental engine.
  """
end
