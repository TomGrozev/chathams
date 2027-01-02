defmodule Chathams.Ledger.Purchase do
  @moduledoc """
  One filled price box of a row.

  A purchase is written only for a box that held ink. An empty box makes no
  record. `read_amount`, `characters`, `score` and `cuts` are what the reader
  saw; they never change. `amount` is the value that will count, set by the
  admin's decision, and `review_state` says how it was decided:

    * `"open"` — not yet decided.
    * `"confirmed"` — the admin confirmed `read_amount`.
    * `"saved"` — the admin typed a different `amount`.
    * `"empty"` — the admin marked the box empty; `amount` is nil.
    * `"unreadable"` — the admin marked the box unreadable; it stays open for
      review until it is saved with a value or marked empty.

  Purchases on a page excluded with any reason never count in a balance or a
  report, before or after Post.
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

  schema "purchases" do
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
  def changeset(purchase, attrs) do
    purchase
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
    |> validate_number(:number, greater_than_or_equal_to: 1, less_than_or_equal_to: 12)
    |> validate_inclusion(:review_state, ~w(open confirmed saved empty unreadable))
    |> validate_number(:read_amount, greater_than_or_equal_to: 0)
    |> validate_number(:amount, greater_than_or_equal_to: 0)
    |> unique_constraint([:row_id, :number])
    |> foreign_key_constraint(:row_id)
  end
end
