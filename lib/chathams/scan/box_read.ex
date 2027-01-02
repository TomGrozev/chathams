defmodule Chathams.Scan.BoxRead do
  @moduledoc """
  One price box or cash paid box of a read row.

  `crop` is the box as scanned, an 8-bit greyscale PNG, for the review screen.
  It is nil when the box held no ink; the page image still shows the box. An
  inked box keeps its crop even when no valid amount was read.
  `amount` is the read amount, or nil when the box held no ink or the line
  reader did not read a valid amount. `characters` holds the characters of the
  read text in order, each with the reading's score; `score` is the line
  reader's lowest character score, or 0.0 when the reading is doubtful.
  `cuts` is always empty: the line reader reads a box whole. The field stays
  because the ledger and review screen still carry cuts.

  Deliberately holds no review state, confirmed amount or threshold decision.
  Those belong to the ledger, not the reader.
  """

  @type kind :: :price_box | :cash_paid_box

  @typedoc """
  One character of the read text, with the reading's score.
  """
  @type character :: %{char: String.t(), score: float()}

  @type t :: %__MODULE__{
          kind: kind(),
          number: pos_integer(),
          amount: Decimal.t() | nil,
          characters: [character()],
          score: float() | nil,
          cuts: [pos_integer()],
          crop: binary() | nil
        }

  defstruct [:kind, :number, :amount, :score, :crop, characters: [], cuts: []]
end
