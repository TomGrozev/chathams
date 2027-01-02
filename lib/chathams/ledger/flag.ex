defmodule Chathams.Ledger.Flag do
  @moduledoc """
  One thing an admin must decide before a scan can be posted.

  A flag is derived, never stored. `Chathams.Ledger.list_flags/1` rebuilds it
  from the read records that are still open, so a decided flag simply stops
  appearing.

  The kinds are the spec's, in the order the review screen shows them:

    * `:page_flag` — the page's corner markers were missing, so the page was
      not straightened.
    * `:low_score_amount` — a price box or cash paid box has a character below
      the review threshold.
    * `:cut_split_box` — a box was read through at least one cut.
    * `:handwritten_sid` — a blank row's sid is not certain, or a printed row's
      QR code did not read, so the row needs an owner.
    * `:duplicate_page` — the page matches an earlier page.

  The four box and row kinds keep the spec's relative order. A page flag is
  shown first because a page that could not be straightened has no reads to
  review and must be excluded or rescanned before its rows can be trusted.

  Inside a kind the worst case comes first. For the score kinds that is the
  lowest score; for a duplicate it is the highest match share. Ties go by page,
  then row, then box number.

  `box` is the read record a box flag points at, so the review screen can show
  its characters, cuts and crop through the page read. `read_value` is the
  value the one amount field starts with: a `Decimal` for a box, the sid string
  for a handwritten sid, and nil for a page or duplicate flag.
  """

  alias Chathams.Ledger.{CashPaidBoxRead, DuplicateFlag, Purchase, Row}
  alias Chathams.Scans.Page

  @typedoc """
  The flag kinds, in review order.
  """
  @type kind ::
          :page_flag
          | :low_score_amount
          | :cut_split_box
          | :handwritten_sid
          | :duplicate_page

  @type t :: %__MODULE__{
          kind: kind(),
          score: float() | nil,
          page: Page.t(),
          row: Row.t() | nil,
          box: Purchase.t() | CashPaidBoxRead.t() | nil,
          read_value: Decimal.t() | String.t() | nil,
          duplicate: DuplicateFlag.t() | nil
        }

  defstruct [:kind, :score, :page, :row, :box, :read_value, :duplicate]
end
