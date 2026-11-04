defmodule Chathams.Repo.Migrations.AddNotStaffTextToSettings do
  use Ecto.Migration

  # The column default fills the settings row that already exists. New rows
  # take their value from `Chathams.Settings.defaults/0`, like every setting.
  def change do
    alter table(:settings) do
      add :not_staff_text, :string,
        null: false,
        default: "You are not set up as staff. Ask an admin."
    end
  end
end
