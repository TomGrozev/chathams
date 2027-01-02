defmodule Chathams.Repo.Migrations.CreateStaff do
  use Ecto.Migration

  def change do
    create table(:staff, primary_key: false) do
      add :sid, :string, size: 7, primary_key: true
      add :first_name, :string, null: false
      add :last_name, :string, null: false
      add :email, :string
      add :deactivated_at, :utc_datetime
      add :not_in_directory, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    # The sid is always seven characters, letters first then digits, in
    # capitals. The changeset upcases input; this keeps every writer honest,
    # including a raw correction through psql.
    create constraint(:staff, :sid_format,
             check: "char_length(sid) = 7 AND sid ~ '^[A-Z]+[0-9]*$'"
           )
  end
end
