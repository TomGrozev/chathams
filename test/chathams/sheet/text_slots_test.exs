defmodule Chathams.Sheet.TextSlotsTest do
  # The shared DB sandbox is not touched here; the test runs in one process.
  use Chathams.DataCase, async: true

  alias Chathams.Settings
  alias Chathams.Settings.Setting

  @max_lengths %{
    sheet_title: 30,
    sheet_tagline: 80,
    sheet_purchases_heading: 20,
    sheet_cash_paid_heading: 18,
    sheet_blank_row_instruction: 80,
    sheet_footer_line_1: 60,
    sheet_footer_line_2: 100
  }

  # The texts of one instruction block share one slot and so one limit.
  @instruction_blocks [
    {[:sheet_instruction_1_lead, :sheet_instruction_1_body], 130},
    {[:sheet_instruction_2_lead, :sheet_instruction_2_body], 110},
    {[:sheet_instruction_3_lead, :sheet_instruction_3_body], 110},
    {[:sheet_instruction_4_lead, :sheet_instruction_4_body, :sheet_portal_address], 110}
  ]

  test "the default texts are valid" do
    assert Setting.changeset(%Setting{}, Settings.defaults()).valid?
  end

  test "every sheet text slot accepts its maximum length" do
    for {key, max} <- @max_lengths do
      assert changeset(%{key => text(max)}).valid?,
             "#{key} rejected its maximum length of #{max}"
    end
  end

  test "every sheet text slot rejects one character over its maximum" do
    for {key, max} <- @max_lengths do
      assert Map.has_key?(errors_on(changeset(%{key => text(max + 1)})), key)
    end
  end

  test "an instruction lead has its own maximum" do
    for {[lead, body | _], _max} <- @instruction_blocks do
      assert changeset(%{lead => text(30), body => "Body"}).valid?
      assert Map.has_key?(errors_on(changeset(%{lead => text(31), body => "Body"})), lead)
    end
  end

  test "the texts of an instruction block share one maximum" do
    for {[first | rest] = fields, max} <- @instruction_blocks do
      attrs = Map.new(rest, &{&1, text(20)})
      room = max - 20 * length(rest)
      # The lead has its own lower maximum, so the body takes the rest.
      attrs = Map.merge(attrs, %{first => text(10), hd(rest) => text(20 + room - 10)})

      assert changeset(attrs).valid?, "#{inspect(fields)} rejected #{max} characters"

      for field <- fields do
        errors = errors_on(changeset(Map.update!(attrs, field, &(&1 <> "W"))))
        assert [message] = errors[field]
        assert message =~ "at most #{max} characters together"
      end
    end
  end

  test "saved text over a limit does not stop other settings from being saved" do
    saved = %{
      Settings.default()
      | sheet_title: text(40),
        sheet_instruction_4_lead: text(30),
        sheet_instruction_4_body: text(150),
        sheet_portal_address: text(120)
    }

    form_params =
      saved |> Map.take(Map.keys(Settings.defaults())) |> Map.put(:reminder_weekday, 3)

    assert Setting.changeset(saved, form_params).valid?
  end

  defp changeset(attrs) do
    Setting.changeset(Settings.default(), Map.merge(Settings.defaults(), attrs))
  end

  defp text(length), do: String.duplicate("W", length)
end
