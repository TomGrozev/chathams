defmodule Chathams.Reminders.Reminder do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  @type level :: :normal | :firm

  @type t :: %__MODULE__{
          id: integer() | nil,
          staff_sid: String.t() | nil,
          sent_on: Date.t() | nil,
          sent_at: DateTime.t() | nil,
          balance: Decimal.t() | nil,
          amount_due: Decimal.t() | nil,
          level: level() | nil,
          staff: Chathams.Accounts.Staff.t() | Ecto.Association.NotLoaded.t() | nil
        }

  schema "reminders" do
    belongs_to :staff, Chathams.Accounts.Staff,
      foreign_key: :staff_sid,
      references: :sid,
      type: :string

    # The day the reminder was due. The unique index on this day with the staff
    # member is what stops a second run of the job sending twice.
    field :sent_on, :date
    field :sent_at, :utc_datetime
    # The balance the reminder test saw, less pending claims: the amount that
    # decides whether a reminder goes out. `balance` keeps the full balance the
    # email and statement show.
    field :amount_due, :decimal
    field :balance, :decimal
    field :level, Ecto.Enum, values: [:normal, :firm]

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(reminder, attrs) do
    reminder
    |> cast(attrs, [:staff_sid, :sent_on, :sent_at, :balance, :amount_due, :level])
    |> validate_required([:staff_sid, :sent_on, :sent_at, :balance, :amount_due, :level])
    |> unique_constraint([:staff_sid, :sent_on], name: :reminders_staff_sid_sent_on_index)
  end
end
