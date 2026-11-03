defmodule ChathamsWeb.Admin.SettingsLive do
  @moduledoc false

  alias Chathams.Settings
  alias Chathams.Settings.Setting

  use Blank.AdminPage,
    schema: Setting,
    name: "settings",
    plural_name: "Chathams settings",
    icon: "hero-cog-6-tooth",
    index_fields: [
      :review_threshold,
      :duplicate_min_filled_boxes,
      :duplicate_match_share,
      :scan_retention_days,
      :reminder_limit,
      :updated_at
    ],
    index_buttons: [
      new: nil,
      import: nil,
      export: nil,
      edit: [
        icon: "hero-pencil-square",
        variant: "primary",
        text: "Edit settings",
        action: :patch,
        path: "1/edit"
      ]
    ],
    edit_fields: [
      :review_threshold,
      :duplicate_min_filled_boxes,
      :duplicate_match_share,
      :scan_retention_days,
      :reminder_limit,
      :reminder_interval_weeks,
      :reminder_weekday,
      :reminders_enabled,
      :reminders_before_firm,
      :reminder_text_normal,
      :reminder_text_firm,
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
      :sheet_portal_address
    ]

  @impl Blank.AdminPage
  def admin_hook(:mount, _params, socket) do
    Settings.ensure_exists!()
    socket
  end
end
