defmodule Chathams.Repo.Migrations.AddImageKeyToProducts do
  use Ecto.Migration

  def change do
    alter table(:products) do
      add :image_key, :string
    end
  end
end
