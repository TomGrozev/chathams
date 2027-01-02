defmodule Chathams.Repo.Migrations.CreateSettings do
  use Ecto.Migration

  def change do
    create table(:settings, primary_key: false) do
      add :id, :integer, primary_key: true
      add :review_threshold, :float, null: false
      add :duplicate_min_filled_boxes, :integer, null: false
      add :duplicate_match_share, :integer, null: false
      add :scan_retention_days, :integer, null: false
      add :reminder_limit, :numeric, precision: 10, scale: 2, null: false
      add :reminder_interval_weeks, :integer, null: false
      add :reminder_weekday, :integer, null: false
      add :reminders_enabled, :boolean, null: false
      add :reminder_text_normal, :text, null: false
      add :reminder_text_firm, :text, null: false
      add :reminders_before_firm, :integer, null: false
      add :bank_details, :text, null: false
      add :email_sender, :string, null: false

      add :sheet_title, :string, null: false
      add :sheet_tagline, :string, null: false
      add :sheet_instruction_1_lead, :string, null: false
      add :sheet_instruction_1_body, :string, null: false
      add :sheet_instruction_2_lead, :string, null: false
      add :sheet_instruction_2_body, :string, null: false
      add :sheet_instruction_3_lead, :string, null: false
      add :sheet_instruction_3_body, :string, null: false
      add :sheet_instruction_4_lead, :string, null: false
      add :sheet_instruction_4_body, :string, null: false
      add :sheet_purchases_heading, :string, null: false
      add :sheet_cash_paid_heading, :string, null: false
      add :sheet_blank_row_instruction, :string, null: false
      add :sheet_footer_line_1, :string, null: false
      add :sheet_footer_line_2, :string, null: false
      add :sheet_portal_address, :string, null: false

      timestamps(type: :utc_datetime)
    end
  end
end
