defmodule Chathams.Ledger.Collection do
  @moduledoc """
  One collection, derived from the collection dates of scans.

  Scans with the same `collected_on` belong to one collection. `period` is the
  span from the previous distinct collection date to this one, and `scans` holds
  the scans of that date.
  """

  alias Chathams.Ledger.Period
  alias Chathams.Scans.Scan

  @type t :: %__MODULE__{
          collected_on: Date.t(),
          period: Period.t(),
          scans: [Scan.t()]
        }

  defstruct [:collected_on, :period, scans: []]
end
