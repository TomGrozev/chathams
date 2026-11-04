defmodule Chathams.Scan.BoxRead do
  @moduledoc """
  One price box or cash paid box of a read row.

  `crop` is the box as scanned, an 8-bit greyscale PNG, for the review screen.
  It is nil when the box held no ink; the page image still shows the box.
  `amount` is the read amount, or nil when the box held no ink. `characters`
  holds the recognised glyphs in x order, each with its class score; `score` is
  the lowest of those scores. `cuts` holds the pixel columns inside the crop
  where the cut search split joined glyphs, and is empty when the box was read
  whole.

  Deliberately holds no review state, confirmed amount or threshold decision.
  Those belong to the ledger, not the reader.
  """

  @type kind :: :price_box | :cash_paid_box

  @typedoc """
  One recognised glyph: its class, its top-1 score, and its left edge in pixels
  of `crop`.
  """
  @type character :: %{char: String.t(), score: float(), x_px: non_neg_integer()}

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
