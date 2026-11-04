defmodule Chathams.Ledger.Row do
  @moduledoc """
  One row band of a page, materialised from the page read.

  `kind` is `"printed"` or `"blank"`. `sid` is the seven-character read sid,
  with `?` at each position that did not read; `sid_source` says whether it
  came from the row's QR code or from its seven sid cells. `cells` keeps the
  per-cell characters, scores and crop keys, so review can rank Directory
  candidates by the characters that did read.

  `staff_sid` is nil until an admin decides the row: match it to an existing
  staff member, import a Directory entry, or create a staff member marked
  "not in Directory". A row with no filled boxes needs no owner and is never
  matched.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Chathams.Accounts.Staff
  alias Chathams.Scans.Page

  @type kind :: :printed | :blank
  @type sid_source :: :qr_code | :sid_cells

  @type t :: %__MODULE__{
          id: integer() | nil,
          page_id: integer() | nil,
          number: integer() | nil,
          kind: String.t() | nil,
          sid: String.t() | nil,
          sid_source: String.t() | nil,
          cells: [map()],
          staff_sid: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "scan_rows" do
    belongs_to :page, Page
    field :number, :integer
    field :kind, :string
    field :sid, :string
    field :sid_source, :string
    field :cells, {:array, :map}, default: []
    belongs_to :staff, Staff, foreign_key: :staff_sid, references: :sid, type: :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(row, attrs) do
    row
    |> cast(attrs, [:page_id, :number, :kind, :sid, :sid_source, :cells, :staff_sid])
    |> validate_required([:page_id, :number, :kind, :sid, :sid_source])
    |> validate_inclusion(:kind, ["printed", "blank"])
    |> validate_inclusion(:sid_source, ["qr_code", "sid_cells"])
    |> unique_constraint([:page_id, :number])
    |> foreign_key_constraint(:page_id)
    |> foreign_key_constraint(:staff_sid)
  end
end
