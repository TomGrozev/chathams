defmodule Chathams.Repo.Migrations.CreateLedger do
  use Ecto.Migration

  def change do
    # Exclusions live on the page, as the ledger data model says. A page is
    # excluded with a reason; "other" also carries the admin's note.
    alter table(:scan_pages) do
      add :excluded_at, :utc_datetime
      add :excluded_by_id, references(:blank_users, on_delete: :nilify_all)
      add :exclusion_reason, :string
      add :exclusion_note, :text
    end

    create constraint(:scan_pages, :exclusion_reason_values,
             check:
               "exclusion_reason IS NULL OR exclusion_reason IN ('duplicate', 'blank_page', 'unreadable', 'other')"
           )

    create constraint(:scan_pages, :exclusion_complete,
             check:
               "(excluded_at IS NULL AND exclusion_reason IS NULL) OR (excluded_at IS NOT NULL AND exclusion_reason IS NOT NULL)"
           )

    create constraint(:scan_pages, :exclusion_other_note,
             check: "exclusion_reason IS DISTINCT FROM 'other' OR exclusion_note IS NOT NULL"
           )

    create table(:scan_rows) do
      add :page_id, references(:scan_pages, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :kind, :string, null: false
      add :sid, :string, size: 7, null: false
      add :sid_source, :string, null: false
      add :cells, {:array, :map}, null: false, default: []

      add :staff_sid,
          references(:staff,
            type: :string,
            column: :sid,
            on_update: :update_all,
            on_delete: :restrict
          )

      timestamps(type: :utc_datetime)
    end

    create unique_index(:scan_rows, [:page_id, :number])
    create index(:scan_rows, [:staff_sid])

    create constraint(:scan_rows, :kind_values, check: "kind IN ('printed', 'blank')")

    create constraint(:scan_rows, :sid_source_values,
             check: "sid_source IN ('qr_code', 'sid_cells')"
           )

    create table(:purchases) do
      add :row_id, references(:scan_rows, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :read_amount, :numeric, precision: 10, scale: 2
      add :characters, {:array, :map}, null: false, default: []
      add :score, :float
      add :cuts, {:array, :integer}, null: false, default: []
      add :review_state, :string, null: false, default: "open"
      add :amount, :numeric, precision: 10, scale: 2

      timestamps(type: :utc_datetime)
    end

    create unique_index(:purchases, [:row_id, :number])
    create constraint(:purchases, :box_number_range, check: "number BETWEEN 1 AND 12")
    create_purchase_constraints(:purchases)

    create table(:cash_paid_box_reads) do
      add :row_id, references(:scan_rows, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :read_amount, :numeric, precision: 10, scale: 2
      add :characters, {:array, :map}, null: false, default: []
      add :score, :float
      add :cuts, {:array, :integer}, null: false, default: []
      add :review_state, :string, null: false, default: "open"
      add :amount, :numeric, precision: 10, scale: 2

      timestamps(type: :utc_datetime)
    end

    create unique_index(:cash_paid_box_reads, [:row_id, :number])
    create constraint(:cash_paid_box_reads, :box_number_range, check: "number BETWEEN 1 AND 2")
    create_purchase_constraints(:cash_paid_box_reads)

    create table(:payments) do
      add :staff_sid,
          references(:staff,
            type: :string,
            column: :sid,
            on_update: :update_all,
            on_delete: :restrict
          ),
          null: false

      add :amount, :numeric, precision: 10, scale: 2, null: false
      add :method, :string, null: false
      add :received_on, :date, null: false
      add :recorded_by_id, references(:blank_users, on_delete: :nilify_all)
      add :row_id, references(:scan_rows, on_delete: :nilify_all)
      add :payment_claim_id, :integer

      timestamps(type: :utc_datetime)
    end

    create index(:payments, [:staff_sid])
    create index(:payments, [:received_on])
    create constraint(:payments, :method_values, check: "method IN ('cash', 'bank_transfer')")
    create constraint(:payments, :amount_not_negative, check: "amount >= 0")

    create table(:adjustments) do
      add :staff_sid,
          references(:staff,
            type: :string,
            column: :sid,
            on_update: :update_all,
            on_delete: :restrict
          ),
          null: false

      add :amount, :numeric, precision: 10, scale: 2, null: false
      add :reason, :text, null: false
      add :entry_date, :date, null: false
      add :entered_by_id, references(:blank_users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:adjustments, [:staff_sid])
    create index(:adjustments, [:entry_date])

    create table(:cash_counts) do
      add :counted_on, :date, null: false
      add :amount, :numeric, precision: 10, scale: 2, null: false
      add :counted_by_id, references(:blank_users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create table(:duplicate_flags) do
      add :page_id, references(:scan_pages, on_delete: :delete_all), null: false
      add :matching_page_id, references(:scan_pages, on_delete: :delete_all), null: false
      add :match_share, :integer, null: false
      add :decision, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:duplicate_flags, [:page_id, :matching_page_id])

    create constraint(:duplicate_flags, :decision_values,
             check: "decision IS NULL OR decision IN ('keep', 'exclude')"
           )

    create constraint(:duplicate_flags, :match_share_range,
             check: "match_share BETWEEN 0 AND 100"
           )
  end

  defp create_purchase_constraints(table) do
    create constraint(table, :review_state_values,
             check: "review_state IN ('open', 'confirmed', 'saved', 'empty', 'unreadable')"
           )

    create constraint(table, :read_amount_not_negative, check: "read_amount >= 0")
    create constraint(table, :amount_not_negative, check: "amount >= 0")
  end
end
