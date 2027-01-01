defmodule Chathams.Repo.Migrations.LinkPaymentsToCashPaidBoxes do
  use Ecto.Migration

  def up do
    alter table(:payments) do
      add :cash_paid_box_read_id, references(:cash_paid_box_reads, on_delete: :nilify_all)
    end

    create unique_index(:payments, [:cash_paid_box_read_id])

    # Link a cash payment to its box only when both the box on the row and the
    # payment for that box are unique: a row holds up to two cash boxes, and a
    # scan posted twice holds duplicate payments, so anything else is ambiguous.
    execute """
    UPDATE payments p
    SET cash_paid_box_read_id = (
      SELECT b.id
      FROM cash_paid_box_reads b
      WHERE b.row_id = p.row_id
        AND b.review_state IN ('confirmed', 'saved')
        AND b.amount = p.amount
    )
    WHERE p.method = 'cash'
      AND p.row_id IS NOT NULL
      AND (
        SELECT count(*)
        FROM cash_paid_box_reads b
        WHERE b.row_id = p.row_id
          AND b.review_state IN ('confirmed', 'saved')
          AND b.amount = p.amount
      ) = 1
      AND (
        SELECT count(*)
        FROM payments p2
        WHERE p2.method = 'cash'
          AND p2.row_id = p.row_id
          AND p2.amount = p.amount
      ) = 1
    """
  end

  def down do
    drop unique_index(:payments, [:cash_paid_box_read_id])

    alter table(:payments) do
      remove :cash_paid_box_read_id
    end
  end
end
