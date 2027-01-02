defmodule Chathams.Repo.Migrations.CreateReminders do
  use Ecto.Migration

  def change do
    create table(:reminders) do
      add :staff_sid,
          references(:staff,
            type: :string,
            column: :sid,
            on_update: :update_all,
            on_delete: :restrict
          ),
          null: false

      add :sent_on, :date, null: false
      add :sent_at, :utc_datetime, null: false
      # The balance the shop sees, and the amount the reminder was decided on:
      # that balance less the staff member's pending claims.
      add :balance, :numeric, precision: 10, scale: 2, null: false
      add :amount_due, :numeric, precision: 10, scale: 2, null: false
      add :level, :string, null: false

      timestamps(type: :utc_datetime)
    end

    # One reminder per staff member per due day, even when the job runs twice.
    create unique_index(:reminders, [:staff_sid, :sent_on])
    create index(:reminders, [:sent_on])

    create constraint(:reminders, :level_values, check: "level IN ('normal', 'firm')")

    # How many reminders the staff member has had in a row. It is reset on the
    # first daily run that finds them at or below the limit, so the firm text
    # follows a continuous run of reminders and not a lifetime count.
    alter table(:staff) do
      add :reminder_streak, :integer, null: false, default: 0
    end

    create constraint(:staff, :reminder_streak_not_negative, check: "reminder_streak >= 0")
  end
end
