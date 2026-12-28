defmodule Chathams.Ledger.Collection do
  @moduledoc """
  One collection, derived from the collection dates of scans.

  Scans with the same `collected_on` belong to one collection, and `scans` holds
  the scans of that date.
  """

  alias Chathams.Scans.Scan

  @type t :: %__MODULE__{
          collected_on: Date.t(),
          scans: [Scan.t()]
        }

  defstruct [:collected_on, scans: []]
end
