defmodule Chathams.Ledger.CashCount do
  @moduledoc """
  A count of the cash box on a date.

  A cash count changes no balance and links to no scan. The Payments report
  compares it with the cash payments received since the previous count, so an
  admin can see cash that no staff member claimed.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @derive {
    Blank.Schema,
    fields: [
      counted_on: [label: "Counted on"],
      amount: [label: "Amount"],
      counted_by: [display_field: :email]
    ],
    identity_field: nil,
    order_field: nil
  }

  @type t :: %__MODULE__{
          id: integer() | nil,
          counted_on: Date.t() | nil,
          amount: Decimal.t() | nil,
          counted_by_id: integer() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "cash_counts" do
    field :counted_on, :date
    field :amount, :decimal
    belongs_to :counted_by, Blank.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(cash_count, attrs) do
    cash_count
    |> cast(attrs, [:counted_on, :amount, :counted_by_id])
    |> validate_required([:counted_on, :amount])
    |> validate_number(:amount, greater_than_or_equal_to: 0)
  end
end
