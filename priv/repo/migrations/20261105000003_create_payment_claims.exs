defmodule Chathams.Repo.Migrations.CreatePaymentClaims do
  use Ecto.Migration

  def change do
    create table(:payment_claims) do
      add :staff_sid,
          references(:staff,
            type: :string,
            column: :sid,
            on_update: :update_all,
            on_delete: :restrict
          ),
          null: false

      add :amount, :numeric, precision: 10, scale: 2, null: false
      add :paid_on, :date, null: false
      add :note, :text
      add :status, :string, null: false, default: "pending"
      add :rejection_reason, :text

      timestamps(type: :utc_datetime)
    end

    create index(:payment_claims, [:staff_sid])
    create index(:payment_claims, [:status])
    create index(:payments, [:payment_claim_id])

    # The ledger migration creates the column before this table exists, so the
    # reference is added here rather than inline with the column. The column is
    # bigint because `payment_claims.id` is a bigserial.
    alter table(:payments) do
      modify :payment_claim_id,
             references(:payment_claims, type: :bigint, on_delete: :restrict),
             from: :bigint
    end

    create constraint(:payment_claims, :status_values,
             check: "status IN ('pending', 'confirmed', 'rejected', 'cancelled')"
           )

    create constraint(:payment_claims, :amount_not_negative, check: "amount >= 0")

    create constraint(:payment_claims, :rejected_reason_present,
             check:
               "status <> 'rejected' OR (rejection_reason IS NOT NULL AND btrim(rejection_reason) <> '')"
           )
  end
end
