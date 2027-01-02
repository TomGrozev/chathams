defmodule Chathams.Ledger.Adjustment do
  @moduledoc """
  An amount an admin adds to or takes from a staff member's balance.

  `amount` is signed: positive adds to what the staff member owes, negative
  takes away. `reason` is required. The adjustment counts in a balance by
  `entry_date`, which defaults to today when an admin records it.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Chathams.Accounts.Staff

  @derive {
    Blank.Schema,
    fields: [
      staff: [display_field: :full_name],
      staff_sid: [label: "Staff SID"],
      amount: [label: "Signed amount"],
      reason: [label: "Reason"],
      entry_date: [label: "Entry date"],
      entered_by: [display_field: :email]
    ],
    identity_field: nil,
    order_field: nil
  }

  @type t :: %__MODULE__{
          id: integer() | nil,
          staff_sid: String.t() | nil,
          amount: Decimal.t() | nil,
          reason: String.t() | nil,
          entry_date: Date.t() | nil,
          entered_by_id: integer() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "adjustments" do
    belongs_to :staff, Staff, foreign_key: :staff_sid, references: :sid, type: :string
    field :amount, :decimal
    field :reason, :string
    field :entry_date, :date
    belongs_to :entered_by, Blank.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(adjustment, attrs) do
    adjustment
    |> cast(attrs, [:staff_sid, :amount, :reason, :entry_date, :entered_by_id])
    |> validate_required([:staff_sid, :amount, :reason, :entry_date])
    |> validate_length(:reason, min: 1)
    |> foreign_key_constraint(:staff_sid)
  end
end
