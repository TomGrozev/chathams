defmodule Chathams.Sheet.TextSlotsTest do
  # The shared DB sandbox is not touched here; the test runs in one process.
  use Chathams.DataCase, async: true

  alias Chathams.Settings
  alias Chathams.Settings.Setting

  @max_lengths %{
    sheet_title: 40,
    sheet_tagline: 80,
    sheet_instruction_1_lead: 30,
    sheet_instruction_1_body: 150,
    sheet_instruction_2_lead: 30,
    sheet_instruction_2_body: 150,
    sheet_instruction_3_lead: 30,
    sheet_instruction_3_body: 150,
    sheet_instruction_4_lead: 30,
    sheet_instruction_4_body: 150,
    sheet_purchases_heading: 20,
    sheet_cash_paid_heading: 20,
    sheet_blank_row_instruction: 80,
    sheet_footer_line_1: 60,
    sheet_footer_line_2: 100,
    sheet_portal_address: 120
  }

  test "every sheet text slot accepts its maximum length" do
    for {key, max} <- @max_lengths do
      attrs = Map.put(Settings.defaults(), key, String.duplicate("W", max))

      assert Setting.changeset(Settings.default(), attrs).valid?,
             "#{key} rejected its maximum length of #{max}"
    end
  end

  test "every sheet text slot rejects one character over its maximum" do
    for {key, max} <- @max_lengths do
      attrs = Map.put(Settings.defaults(), key, String.duplicate("W", max + 1))
      changeset = Setting.changeset(Settings.default(), attrs)

      refute changeset.valid?
      assert {_, _} = Enum.find(errors_on(changeset), fn {field, _} -> field == key end)
    end
  end
end
