defmodule Chathams.Scan.RowRead do
  @moduledoc """
  One row band of a read page.

  A printed row carries the sid decoded from its QR code. A blank row carries
  seven `Chathams.Scan.CellRead` structs with per-cell characters and scores.
  Both kinds carry the row's `Chathams.Scan.BoxRead` structs.

  `sid` is best effort: seven characters in capitals, with `?` at every
  position that did not read. A printed row whose QR code did not decode, and
  a blank row with cells that held no ink, come back as `"???????"` and the
  matching set of `?` characters. The per-cell reads stay available so seam 2
  can rank Directory matches by matching characters.

  Deliberately does not match the sid to staff or the Directory, and does not
  decide whether the row needs review.
  """

  alias Chathams.Scan.{BoxRead, CellRead}

  @type kind :: :printed | :blank
  @type sid_source :: :qr_code | :sid_cells

  @type t :: %__MODULE__{
          number: pos_integer(),
          kind: kind(),
          sid: String.t(),
          sid_source: sid_source(),
          cells: [CellRead.t()],
          boxes: [BoxRead.t()]
        }

  defstruct [:number, :kind, :sid, :sid_source, cells: [], boxes: []]
end
