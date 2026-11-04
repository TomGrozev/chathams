defmodule Chathams.Scan.CellRead do
  @moduledoc """
  One sid cell of a blank row.

  `crop` is the cell as scanned, an 8-bit greyscale PNG, for the review screen.
  `char` and `score` are nil when the cell held no ink after the component
  rules.

  Deliberately does not run the cut search: a sid cell holds one glyph. It also
  does not decide whether the cell is confident enough; seam 2 compares `score`
  with the review threshold.
  """

  @type t :: %__MODULE__{
          position: pos_integer(),
          char: String.t() | nil,
          score: float() | nil,
          crop: binary()
        }

  defstruct [:position, :char, :score, :crop]
end
