defmodule Chathams.Repo.Migrations.CreateScans do
  use Ecto.Migration

  def change do
    create table(:scans) do
      add :uploaded_at, :utc_datetime, null: false
      add :uploaded_by_id, references(:blank_users, on_delete: :nilify_all)
      add :original_file_name, :string, null: false
      add :page_count, :integer
      add :collected_on, :date, null: false
      add :file_sha256, :string, null: false
      add :status, :string, null: false, default: "reading"
      add :read_error, :text
      add :posted_at, :utc_datetime
      add :posted_by_id, references(:blank_users, on_delete: :nilify_all)
      add :files_expired_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:scans, [:file_sha256])
    create index(:scans, [:status])
    create index(:scans, [:collected_on])

    create constraint(:scans, :file_sha256_format, check: "file_sha256 ~ '^[0-9a-f]{64}$'")

    create constraint(:scans, :status_values,
             check: "status IN ('reading', 'in_review', 'posted', 'expired', 'failed')"
           )

    create table(:scan_pages) do
      add :scan_id, references(:scans, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :status, :string, null: false
      add :image_key, :string, null: false
      add :read, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create unique_index(:scan_pages, [:scan_id, :number])
  end
end
