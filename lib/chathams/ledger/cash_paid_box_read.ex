defmodule Chathams.Ledger.CashPaidBoxRead do
  @moduledoc """
  One filled cash paid box of a row.

  The shape and the review rules are the price box's: the box number is 1 or 2
  instead of 1 to 12, and a confirmed read becomes a cash `Chathams.Ledger.Payment`
  at Post, linked to its row. An empty box makes no record.

  `review_state` holds the same values as a purchase. A box marked unreadable
  stays open until it is saved with a value or marked empty.

  Reads on a page excluded with any reason never become payments, before or
  after Post.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Chathams.Ledger.Row
  alias Chathams.Scan.BoxRead

  @type review_state :: :open | :confirmed | :saved | :empty | :unreadable

  @type t :: %__MODULE__{
          id: integer() | nil,
          row_id: integer() | nil,
          number: integer() | nil,
          read_amount: Decimal.t() | nil,
          characters: [BoxRead.character()],
          score: float() | nil,
          cuts: [integer()],
          review_state: String.t() | nil,
          amount: Decimal.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "cash_paid_box_reads" do
    belongs_to :row, Row
    field :number, :integer
    field :read_amount, :decimal
    field :characters, {:array, :map}, default: []
    field :score, :float
    field :cuts, {:array, :integer}, default: []
    field :review_state, :string, default: "open"
    field :amount, :decimal

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(cash_paid_box_read, attrs) do
    cash_paid_box_read
    |> cast(attrs, [
      :row_id,
      :number,
      :read_amount,
      :characters,
      :score,
      :cuts,
      :review_state,
      :amount
    ])
    |> validate_required([:row_id, :number, :review_state])
    |> validate_number(:number, greater_than_or_equal_to: 1, less_than_or_equal_to: 2)
    |> validate_inclusion(:review_state, ~w(open confirmed saved empty unreadable))
    |> validate_number(:read_amount, greater_than_or_equal_to: 0)
    |> validate_number(:amount, greater_than_or_equal_to: 0)
    |> unique_constraint([:row_id, :number])
    |> foreign_key_constraint(:row_id)
  end
end
