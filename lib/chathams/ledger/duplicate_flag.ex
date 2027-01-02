defmodule Chathams.Ledger.DuplicateFlag do
  @moduledoc """
  A page that matches an earlier page, and the admin's decision about it.

  `match_share` is the percentage of the earlier page's filled boxes that also
  appear on this page. A match is a flag, not a block: an honest repeat purchase
  can still post.

  `decision` is nil until the admin decides, then `"keep"` or `"exclude"`.
  Excluding sets the page's exclusion reason to Duplicate; keeping leaves the
  page in the scan. Post is refused while any duplicate flag has no decision.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Chathams.Scans.Page

  @type decision :: :keep | :exclude

  @type t :: %__MODULE__{
          id: integer() | nil,
          page_id: integer() | nil,
          matching_page_id: integer() | nil,
          match_share: integer() | nil,
          decision: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "duplicate_flags" do
    belongs_to :page, Page
    belongs_to :matching_page, Page
    field :match_share, :integer
    field :decision, :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(duplicate_flag, attrs) do
    duplicate_flag
    |> cast(attrs, [:page_id, :matching_page_id, :match_share, :decision])
    |> validate_required([:page_id, :matching_page_id, :match_share])
    |> validate_inclusion(:decision, ["keep", "exclude"], allow_nil: true)
    |> validate_number(:match_share, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> unique_constraint([:page_id, :matching_page_id])
    |> foreign_key_constraint(:page_id)
    |> foreign_key_constraint(:matching_page_id)
  end
end
