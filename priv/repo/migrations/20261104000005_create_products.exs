defmodule Chathams.Repo.Migrations.CreateProducts do
  use Ecto.Migration

  def change do
    create table(:products) do
      add :name, :string, null: false
      add :price, :numeric, precision: 10, scale: 2, null: false
      add :category, :string
      add :available, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    # The price poster and the admin list read categories, then names.
    create index(:products, [:category, :name])
  end
end
