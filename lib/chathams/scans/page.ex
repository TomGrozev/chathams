defmodule Chathams.Scans.Page do
  @moduledoc """
  One page of a read scan.

  `image_key` points at the straightened greyscale page image in storage.
  `read` holds the page read that `Chathams.Scan.Reader` returned, with each
  box crop replaced by its storage key and each amount written as a string.
  The review step turns this map into rows, purchases and cash paid box reads.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{
          id: integer() | nil,
          scan_id: integer() | nil,
          number: integer() | nil,
          status: String.t() | nil,
          image_key: String.t() | nil,
          read: map(),
          excluded_at: DateTime.t() | nil,
          excluded_by_id: integer() | nil,
          exclusion_reason: String.t() | nil,
          exclusion_note: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "scan_pages" do
    belongs_to :scan, Chathams.Scans.Scan
    field :number, :integer
    field :status, :string
    field :image_key, :string
    field :read, :map, default: %{}
    field :excluded_at, :utc_datetime
    belongs_to :excluded_by, Blank.Accounts.User
    field :exclusion_reason, :string
    field :exclusion_note, :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(page, attrs) do
    page
    |> cast(attrs, [
      :scan_id,
      :number,
      :status,
      :image_key,
      :read,
      :excluded_at,
      :excluded_by_id,
      :exclusion_reason,
      :exclusion_note
    ])
    |> validate_required([:scan_id, :number, :status, :image_key, :read])
    |> unique_constraint([:scan_id, :number])
    |> foreign_key_constraint(:scan_id)
  end
end
