defmodule Chathams.Ledger.CollectionHistory do
  @moduledoc """
  One staff member's records for one collection, as `Chathams.Ledger.staff_history/1`
  returns them.

  `collected_on` nil is the open stretch since the latest collection: payments
  and adjustments that no collection has closed yet. A collection holds the
  payments and adjustments dated after the previous collection, up to and
  including its own date, so the closing balances follow on from each other.
  Purchases are preloaded with `row: [page: :scan]`.
  """

  alias Chathams.Ledger.{Adjustment, Payment, Purchase}

  @type t :: %__MODULE__{
          collected_on: Date.t() | nil,
          purchases: [Purchase.t()],
          payments: [Payment.t()],
          adjustments: [Adjustment.t()],
          closing_balance: Decimal.t()
        }

  @enforce_keys [:collected_on, :closing_balance]
  defstruct [:collected_on, :closing_balance, purchases: [], payments: [], adjustments: []]
end
