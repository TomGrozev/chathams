defmodule Chathams.Claims.PaymentClaim do
  @moduledoc """
  A staff member's statement that they paid by bank transfer.

  A claim changes no balance until an admin confirms it. It keeps what the
  staff member claimed: the confirmed amount and date live on the payment that
  confirmation creates. A claim is cancelled by its staff member or decided
  once by an admin; it is never edited.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Chathams.Accounts.Staff

  @statuses ~w(pending confirmed rejected cancelled)

  @derive {
    Blank.Schema,
    fields: [
      staff: [display_field: :full_name],
      staff_sid: [label: "Staff SID"],
      amount: [label: "Amount"],
      paid_on: [label: "Date paid"],
      note: [label: "Note"],
      status: [label: "Status"],
      rejection_reason: [label: "Rejection reason"],
      inserted_at: [label: "Claimed at"]
    ],
    identity_field: nil,
    order_field: nil
  }

  @type t :: %__MODULE__{
          id: integer() | nil,
          staff_sid: String.t() | nil,
          amount: Decimal.t() | nil,
          paid_on: Date.t() | nil,
          note: String.t() | nil,
          status: String.t() | nil,
          rejection_reason: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "payment_claims" do
    belongs_to :staff, Staff, foreign_key: :staff_sid, references: :sid, type: :string
    field :amount, :decimal
    field :paid_on, :date
    field :note, :string
    field :status, :string, default: "pending"
    field :rejection_reason, :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(claim, attrs) do
    claim
    |> cast(attrs, [:amount, :paid_on, :note, :rejection_reason])
    |> validate_required([:amount, :paid_on])
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:amount, greater_than_or_equal_to: 0)
    |> validate_length(:note, max: 500)
  end

  @doc false
  @spec new_changeset(String.t(), map()) :: Ecto.Changeset.t()
  def new_changeset(staff_sid, attrs) do
    %__MODULE__{}
    |> changeset(attrs)
    |> put_change(:staff_sid, staff_sid)
    |> put_change(:status, "pending")
    |> validate_required([:staff_sid])
    |> foreign_key_constraint(:staff_sid)
  end

  @doc false
  @spec decision_changeset(t(), String.t(), String.t() | nil) :: Ecto.Changeset.t()
  def decision_changeset(claim, status, reason \\ nil) do
    claim
    |> change(status: status, rejection_reason: reason)
    |> validate_required([:status])
    |> validate_inclusion(:status, @statuses)
    |> validate_rejection_reason()
  end

  defp validate_rejection_reason(changeset) do
    if get_field(changeset, :status) == "rejected" do
      changeset
      |> validate_required(:rejection_reason)
      |> validate_change(:rejection_reason, &blank_reason/2)
    else
      changeset
    end
  end

  defp blank_reason(:rejection_reason, reason) when is_binary(reason) do
    if String.trim(reason) == "", do: [rejection_reason: "can't be blank"], else: []
  end

  defp blank_reason(_field, _reason), do: []
end
