defmodule Chathams.Ledger.Payment do
  @moduledoc """
  Money a staff member paid, which reduces their balance.

  `method` is `"cash"` or `"bank_transfer"`. A cash payment created at Post
  carries `row_id` and `cash_paid_box_read_id` for the cash paid box it came
  from. A payment created by confirming a payment claim carries
  `payment_claim_id`, the claim it settles.

  Payments count in a balance by `received_on`. A payment on a page excluded
  before Post is never created; an exclusion after Post removes it from every
  balance and report.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Chathams.Accounts.Staff
  alias Chathams.Ledger.{CashPaidBoxRead, Row}

  @derive {
    Blank.Schema,
    fields: [
      staff: [display_field: :full_name],
      staff_sid: [label: "Staff SID"],
      amount: [label: "Amount"],
      method: [label: "Method"],
      received_on: [label: "Received on"],
      recorded_by: [display_field: :email]
    ],
    identity_field: nil,
    order_field: nil
  }

  @type method :: :cash | :bank_transfer

  @type t :: %__MODULE__{
          id: integer() | nil,
          staff_sid: String.t() | nil,
          amount: Decimal.t() | nil,
          method: String.t() | nil,
          received_on: Date.t() | nil,
          recorded_by_id: integer() | nil,
          row_id: integer() | nil,
          cash_paid_box_read_id: integer() | nil,
          payment_claim_id: integer() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "payments" do
    belongs_to :staff, Staff, foreign_key: :staff_sid, references: :sid, type: :string
    field :amount, :decimal
    field :method, :string
    field :received_on, :date
    belongs_to :recorded_by, Blank.Accounts.User
    belongs_to :row, Row
    belongs_to :cash_paid_box_read, CashPaidBoxRead
    field :payment_claim_id, :id

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(payment, attrs) do
    payment
    |> cast(attrs, [
      :staff_sid,
      :amount,
      :method,
      :received_on,
      :recorded_by_id,
      :row_id,
      :cash_paid_box_read_id,
      :payment_claim_id
    ])
    |> validate_required([:staff_sid, :amount, :method, :received_on])
    |> validate_inclusion(:method, ~w(cash bank_transfer))
    |> validate_number(:amount, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:staff_sid)
    |> foreign_key_constraint(:row_id)
    |> foreign_key_constraint(:cash_paid_box_read_id)
    |> unique_constraint(:cash_paid_box_read_id)
  end
end
