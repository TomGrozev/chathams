defmodule Chathams.Accounts.Staff do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  @derive {
    Blank.Schema,
    fields: [
      sid: [searchable: true],
      full_name: [
        select: quote(do: dynamic([s], fragment("concat(?, ' ', ?)", s.first_name, s.last_name))),
        readonly: true
      ],
      email: [searchable: true],
      not_in_directory: [label: "Not in Directory"],
      deactivated_at: [label: "Deactivated at"]
    ],
    identity_field: nil,
    order_field: nil
  }

  @type t :: %__MODULE__{
          sid: String.t() | nil,
          first_name: String.t() | nil,
          last_name: String.t() | nil,
          full_name: String.t() | nil,
          email: String.t() | nil,
          deactivated_at: DateTime.t() | nil,
          not_in_directory: boolean(),
          reminder_streak: non_neg_integer(),
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  @primary_key {:sid, :string, []}
  schema "staff" do
    field :first_name, :string
    field :last_name, :string
    field :full_name, :string, virtual: true
    field :email, :string
    field :deactivated_at, :utc_datetime
    field :not_in_directory, :boolean, default: true
    # Consecutive reminders sent while the staff member stayed above the limit.
    # Only `Chathams.Reminders` writes it.
    field :reminder_streak, :integer, default: 0

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(staff, attrs) do
    staff
    |> cast(attrs, [:sid, :first_name, :last_name, :email, :deactivated_at, :not_in_directory])
    |> update_change(:sid, &normalize_sid/1)
    |> validate_required([:sid, :first_name, :last_name])
    |> validate_length(:sid, is: 7)
    |> validate_format(:sid, ~r/^[A-Z]+[0-9]*$/,
      message: "must be letters first then digits, in capitals"
    )
    |> validate_length(:email, max: 160)
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/, message: "must have the @ sign and no spaces")
    |> unique_constraint(:sid, name: :staff_pkey)
  end

  @doc """
  Normalises an sid to the stored form: trimmed and in capitals.

  The Directory import uses this before looking a staff member up, so a
  lowercase Directory value finds the stored record.
  """
  @spec normalize_sid(String.t() | nil) :: String.t() | nil
  def normalize_sid(sid) when is_binary(sid), do: sid |> String.trim() |> String.upcase()
  def normalize_sid(sid), do: sid
end
