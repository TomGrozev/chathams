defmodule Chathams.Ledger.Period do
  @moduledoc """
  The span a collection covers, derived from collection dates.

  `through` is the collection's own date. `from` is the previous distinct
  collection date, inclusive, or nil for the first collection, which is shown
  as "up to <date>". Periods are derived on every read, so an upload out of
  order recomputes them.
  """

  @type t :: %__MODULE__{
          from: Date.t() | nil,
          through: Date.t()
        }

  defstruct [:from, :through]
end
