defmodule Chathams.Settings.Setting do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  alias Chathams.Sheet.Template

  @derive {
    Blank.Schema,
    # Blank's derive turns literal field names into patterns the compiler reads
    # as impossible matches; nil makes it fall back to the primary key, which
    # for the single settings row is the same value.
    fields: [
      review_threshold: [label: "Review threshold"],
      duplicate_min_filled_boxes: [label: "Duplicate minimum filled boxes"],
      duplicate_match_share: [label: "Duplicate match share (%)"],
      scan_retention_days: [label: "Scan retention (days from Post)"],
      reminder_limit: [label: "Reminder limit ($)"],
      reminder_interval_weeks: [label: "Reminder interval (weeks)"],
      reminder_weekday: [label: "Reminder weekday (1 = Monday)"],
      reminders_enabled: [label: "Reminders enabled"],
      reminder_text_normal: [
        label: "Normal reminder text",
        module: ChathamsWeb.Fields.MultilineText
      ],
      reminder_text_firm: [
        label: "Firm reminder text",
        module: ChathamsWeb.Fields.MultilineText
      ],
      reminders_before_firm: [label: "Reminders in a row before the firm text"],
      bank_details: [label: "Bank details", module: ChathamsWeb.Fields.MultilineText],
      email_sender: [label: "Email sender address"],
      sheet_title: [label: "Ledger sheet title"],
      sheet_tagline: [label: "Ledger sheet tagline"],
      sheet_instruction_1_lead: [label: "Instruction 1 lead"],
      sheet_instruction_1_body: [label: "Instruction 1 body"],
      sheet_instruction_2_lead: [label: "Instruction 2 lead"],
      sheet_instruction_2_body: [label: "Instruction 2 body"],
      sheet_instruction_3_lead: [label: "Instruction 3 lead"],
      sheet_instruction_3_body: [label: "Instruction 3 body"],
      sheet_instruction_4_lead: [label: "Instruction 4 lead"],
      sheet_instruction_4_body: [label: "Instruction 4 body"],
      sheet_purchases_heading: [label: "Purchases column heading"],
      sheet_cash_paid_heading: [label: "Cash paid column heading"],
      sheet_blank_row_instruction: [label: "Blank row sid instruction"],
      sheet_footer_line_1: [label: "Footer line 1"],
      sheet_footer_line_2: [label: "Footer line 2"],
      sheet_portal_address: [label: "Staff portal address"],
      not_staff_text: [label: "Portal text for a person not set up as staff"]
    ],
    identity_field: nil,
    order_field: nil
  }

  @primary_key {:id, :integer, autogenerate: false}
  schema "settings" do
    field :review_threshold, :float
    field :duplicate_min_filled_boxes, :integer
    field :duplicate_match_share, :integer
    field :scan_retention_days, :integer
    field :reminder_limit, :decimal
    field :reminder_interval_weeks, :integer
    field :reminder_weekday, :integer
    field :reminders_enabled, :boolean
    field :reminder_text_normal, :string
    field :reminder_text_firm, :string
    field :reminders_before_firm, :integer
    field :bank_details, :string
    field :email_sender, :string

    field :sheet_title, :string
    field :sheet_tagline, :string
    field :sheet_instruction_1_lead, :string
    field :sheet_instruction_1_body, :string
    field :sheet_instruction_2_lead, :string
    field :sheet_instruction_2_body, :string
    field :sheet_instruction_3_lead, :string
    field :sheet_instruction_3_body, :string
    field :sheet_instruction_4_lead, :string
    field :sheet_instruction_4_body, :string
    field :sheet_purchases_heading, :string
    field :sheet_cash_paid_heading, :string
    field :sheet_blank_row_instruction, :string
    field :sheet_footer_line_1, :string
    field :sheet_footer_line_2, :string
    field :sheet_portal_address, :string

    field :not_staff_text, :string

    timestamps(type: :utc_datetime)
  end

  @fields [
    :review_threshold,
    :duplicate_min_filled_boxes,
    :duplicate_match_share,
    :scan_retention_days,
    :reminder_limit,
    :reminder_interval_weeks,
    :reminder_weekday,
    :reminders_enabled,
    :reminder_text_normal,
    :reminder_text_firm,
    :reminders_before_firm,
    :bank_details,
    :email_sender,
    :sheet_title,
    :sheet_tagline,
    :sheet_instruction_1_lead,
    :sheet_instruction_1_body,
    :sheet_instruction_2_lead,
    :sheet_instruction_2_body,
    :sheet_instruction_3_lead,
    :sheet_instruction_3_body,
    :sheet_instruction_4_lead,
    :sheet_instruction_4_body,
    :sheet_purchases_heading,
    :sheet_cash_paid_heading,
    :sheet_blank_row_instruction,
    :sheet_footer_line_1,
    :sheet_footer_line_2,
    :sheet_portal_address,
    :not_staff_text
  ]

  @doc false
  @spec changeset(struct(), map()) :: Ecto.Changeset.t()
  def changeset(setting, attrs) do
    setting
    |> cast(attrs, @fields)
    |> validate_required(@fields)
    |> validate_number(:review_threshold,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 1
    )
    # Duplicate detection counts the filled boxes of a whole page. An interval or
    # a wait for the firm text longer than a year would in effect turn it off, and
    # the reminder limit is as large as its numeric(10,2) column holds.
    |> validate_number(:duplicate_min_filled_boxes,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to:
        Template.rows_per_page() * (Template.price_box_count() + Template.cash_paid_box_count())
    )
    |> validate_number(:duplicate_match_share,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 100
    )
    |> validate_number(:scan_retention_days,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 3650
    )
    |> validate_number(:reminder_limit,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: Decimal.new("99999999.99")
    )
    |> validate_number(:reminder_interval_weeks,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 52
    )
    |> validate_number(:reminder_weekday,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 7
    )
    |> validate_number(:reminders_before_firm,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 52
    )
    |> validate_format(:email_sender, ~r/^[^@\s]+@[^@\s]+$/, message: "must be an email address")
    |> validate_length(:reminder_text_normal, max: 2000)
    |> validate_length(:reminder_text_firm, max: 2000)
    |> validate_length(:bank_details, max: 500)
    |> validate_length(:email_sender, max: 254)
    |> validate_length(:sheet_title, max: 30)
    |> validate_length(:sheet_tagline, max: 80)
    |> validate_length(:sheet_instruction_1_lead, max: 30)
    |> validate_length(:sheet_instruction_2_lead, max: 30)
    |> validate_length(:sheet_instruction_3_lead, max: 30)
    |> validate_length(:sheet_instruction_4_lead, max: 30)
    |> validate_block([:sheet_instruction_1_lead, :sheet_instruction_1_body], 130)
    |> validate_block([:sheet_instruction_2_lead, :sheet_instruction_2_body], 110)
    |> validate_block([:sheet_instruction_3_lead, :sheet_instruction_3_body], 110)
    |> validate_block(
      [:sheet_instruction_4_lead, :sheet_instruction_4_body, :sheet_portal_address],
      110
    )
    |> validate_length(:sheet_purchases_heading, max: 20)
    |> validate_length(:sheet_cash_paid_heading, max: 18)
    |> validate_length(:sheet_blank_row_instruction, max: 80)
    |> validate_length(:sheet_footer_line_1, max: 60)
    |> validate_length(:sheet_footer_line_2, max: 100)
    |> validate_length(:not_staff_text, max: 200)
  end

  # The texts of one instruction block print in one slot. Only changed texts get
  # the error, so a block saved under an older limit does not stop other settings
  # from being saved.
  defp validate_block(changeset, fields, max) do
    length = fields |> Enum.map(&String.length(get_field(changeset, &1) || "")) |> Enum.sum()

    if length > max do
      fields
      |> Enum.filter(&changed?(changeset, &1))
      |> Enum.reduce(changeset, fn field, changeset ->
        add_error(
          changeset,
          field,
          "the texts of this instruction can be at most %{max} characters together",
          max: max
        )
      end)
    else
      changeset
    end
  end
end
