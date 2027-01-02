defmodule Chathams.SettingsTest do
  use Chathams.DataCase

  alias Chathams.Settings
  alias Chathams.Settings.Setting

  describe "defaults" do
    test "match the spec" do
      settings = Settings.get()

      assert settings.review_threshold == 0.9
      assert settings.duplicate_min_filled_boxes == 3
      assert settings.duplicate_match_share == 80
      assert settings.scan_retention_days == 365
      assert settings.reminder_limit == Decimal.new("0.00")
      assert settings.reminder_interval_weeks == 2
      assert settings.reminder_weekday == 1
      assert settings.reminders_enabled
      assert settings.reminders_before_firm == 3
    end

    test "fill every ledger sheet text slot from the sheet template" do
      settings = Settings.get()

      assert settings.sheet_title == "Chathams ledger"
      assert settings.sheet_tagline == "Write down what you buy. We work out your balance."
      assert settings.sheet_purchases_heading == "Purchases"
      assert settings.sheet_cash_paid_heading == "Cash paid"
      assert settings.sheet_footer_line_1 == "Chathams staff shop"
      assert settings.sheet_portal_address != ""
    end
  end

  describe "get/1" do
    test "returns one setting by name" do
      assert Settings.get(:review_threshold) == 0.9
      assert Settings.get(:reminder_interval_weeks) == 2
    end
  end

  describe "the duplicate minimum" do
    test "can be as high as the boxes on a whole page" do
      # Eight rows, each with twelve price boxes and two cash paid boxes.
      assert Setting.changeset(Settings.get(), %{duplicate_min_filled_boxes: 112}).valid?

      changeset = Setting.changeset(Settings.get(), %{duplicate_min_filled_boxes: 113})
      assert %{duplicate_min_filled_boxes: [_message]} = errors_on(changeset)
    end
  end

  describe "the singleton row" do
    test "is created once with the defaults" do
      first = Settings.ensure_exists!()
      second = Settings.ensure_exists!()

      assert first.id == second.id
      assert first.review_threshold == 0.9
    end
  end
end
