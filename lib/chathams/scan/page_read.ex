defmodule Chathams.Scan.PageRead do
  @moduledoc """
  One page of a scan after reading.

  Holds the straightened greyscale page image, the template that cut it, the
  four marker positions found on it, and one `Chathams.Scan.RowRead` per row
  band. This is the input type of test seam 2, which turns page reads into
  pages, rows, purchases and cash paid box reads.

  Deliberately holds no Ecto record, scan id, exclusion or flag decision.
  Those belong to the ledger, not the reader.
  """

  alias Chathams.Scan.RowRead

  @typedoc """
  A marker found on the rendered page, in pixels of the page before
  straightening, with its ArUco id. The same list is kept when the page cannot
  be straightened.
  """
  @type marker :: %{id: 0..3, x: float(), y: float()}

  @typedoc """
  `:ok` when all four markers were found and the page was straightened.
  `:missing_markers` when one or more were not; `image` then stays the rendered
  page and `rows` is empty.
  """
  @type status :: :ok | :missing_markers

  @type t :: %__MODULE__{
          number: pos_integer(),
          status: status(),
          image: image(),
          width_px: pos_integer(),
          height_px: pos_integer(),
          dpi: pos_integer(),
          template: module(),
          template_version: pos_integer(),
          markers: [marker()],
          rows: [RowRead.t()]
        }

  @typedoc """
  A page rendered at 300 dpi, white paper black ink, encoded as an 8-bit
  greyscale PNG. It is the straightened page when `status` is `:ok`.
  """
  @type image :: binary()

  defstruct [
    :number,
    :status,
    :image,
    :width_px,
    :height_px,
    :dpi,
    :template,
    :template_version,
    markers: [],
    rows: []
  ]
end
