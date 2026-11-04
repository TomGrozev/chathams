defmodule Chathams.Scans.Scan do
  @moduledoc """
  An uploaded scan of filled ledger sheets.

  The status moves `reading` → `in_review` → `posted`. A reading failure is
  `failed` until an admin retries or deletes the scan, and `expired` marks a
  posted scan whose files were deleted after the retention period. The record
  and its balances stay after expiry.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(reading in_review posted expired failed)
  @unposted_statuses ~w(reading in_review failed)

  @derive {
    Blank.Schema,
    fields: [
      uploaded_at: [label: "Uploaded at"],
      original_file_name: [label: "File", searchable: true],
      collected_on: [label: "Collection date"],
      page_count: [label: "Pages"],
      status: [label: "Status"],
      posted_at: [label: "Posted at"],
      files_expired_at: [label: "Files expired at"]
    ],
    identity_field: nil,
    order_field: nil
  }

  @type status :: :reading | :in_review | :posted | :expired | :failed

  @type t :: %__MODULE__{
          id: integer() | nil,
          uploaded_at: DateTime.t() | nil,
          uploaded_by_id: integer() | nil,
          original_file_name: String.t() | nil,
          page_count: integer() | nil,
          collected_on: Date.t() | nil,
          file_sha256: String.t() | nil,
          status: String.t() | nil,
          read_error: String.t() | nil,
          posted_at: DateTime.t() | nil,
          posted_by_id: integer() | nil,
          files_expired_at: DateTime.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "scans" do
    field :uploaded_at, :utc_datetime
    belongs_to :uploaded_by, Blank.Accounts.User
    field :original_file_name, :string
    field :page_count, :integer
    field :collected_on, :date
    field :file_sha256, :string
    field :status, :string, default: "reading"
    field :read_error, :string
    field :posted_at, :utc_datetime
    belongs_to :posted_by, Blank.Accounts.User
    field :files_expired_at, :utc_datetime

    has_many :pages, Chathams.Scans.Page, preload_order: [asc: :number]

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(scan, attrs) do
    scan
    |> cast(attrs, [:collected_on, :original_file_name])
    |> validate_required([:collected_on, :original_file_name])
    |> validate_length(:original_file_name, max: 255)
    |> validate_inclusion(:status, @statuses, allow_nil: true)
    |> unique_constraint(:file_sha256)
  end

  @doc "Every status a scan can hold."
  @spec statuses() :: [String.t()]
  def statuses, do: @statuses

  @doc "True when a scan has not been posted, so an admin may delete it."
  @spec unposted?(t()) :: boolean()
  def unposted?(%__MODULE__{status: status}), do: status in @unposted_statuses
end
