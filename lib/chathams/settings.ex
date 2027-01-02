defmodule Chathams.Settings do
  @moduledoc """
  The one place Chathams reads a setting from.

  Settings live in one Postgres row that Chathams owns. `get/0` and `get/1`
  read that row on every call, so a change saved on the settings page takes
  effect without a restart and without a cache to clear.
  """

  alias Chathams.Repo
  alias Chathams.Settings.Setting

  @singleton_id 1

  @doc """
  Returns every setting.
  """
  @spec get() :: Setting.t()
  def get do
    Repo.get(Setting, @singleton_id) || default()
  end

  @doc """
  Returns one setting by name.
  """
  @spec get(atom()) :: term()
  def get(key) when is_atom(key) do
    get() |> Map.fetch!(key)
  end

  @doc """
  Returns the settings with the spec defaults, used when no row is stored yet.
  """
  @spec default() :: Setting.t()
  def default do
    struct(Setting, Map.put(defaults(), :id, @singleton_id))
  end

  @doc """
  The spec defaults, kept in one place.
  """
  @spec defaults() :: map()
  def defaults do
    %{
      review_threshold: 0.9,
      duplicate_min_filled_boxes: 3,
      duplicate_match_share: 80,
      scan_retention_days: 365,
      reminder_limit: Decimal.new("0.00"),
      reminder_interval_weeks: 2,
      reminder_weekday: 1,
      reminders_enabled: true,
      reminder_text_normal:
        "Your Chathams balance is above the reminder limit. Please pay when you can.",
      reminder_text_firm:
        "Your Chathams balance is still above the reminder limit. Please pay as soon as you can.",
      reminders_before_firm: 3,
      bank_details: "Pay by bank transfer and use your sid as the payment reference.",
      email_sender: "chathams@example.com",
      sheet_title: "Chathams ledger",
      sheet_tagline: "Write down what you buy. We work out your balance.",
      sheet_instruction_1_lead: "Buying?",
      sheet_instruction_1_body:
        "Write the price in a Purchases box, for example 2.50. Several things at once? Write the total in one box.",
      sheet_instruction_2_lead: "Paid cash?",
      sheet_instruction_2_body:
        "Put the cash in the cash box. Write the amount in a Cash paid box, one payment per box.",
      sheet_instruction_3_lead: "Not listed, or row full?",
      sheet_instruction_3_body:
        "Use a blank row at the end. Write your sid in capitals, one letter per box.",
      sheet_instruction_4_lead: "Your balance:",
      sheet_instruction_4_body:
        "Worked out for you after each collection. See it, with your history, at",
      sheet_purchases_heading: "Purchases",
      sheet_cash_paid_heading: "Cash paid",
      sheet_blank_row_instruction: "Write your sid in capitals, one letter in each box.",
      sheet_footer_line_1: "Chathams staff shop",
      sheet_footer_line_2:
        "Keep each amount inside its box. Admins scan this sheet after each collection.",
      sheet_portal_address: "chathams.example",
      not_staff_text: "You are not set up as staff. Ask an admin."
    }
  end

  @doc false
  @spec ensure_exists!() :: Setting.t()
  def ensure_exists! do
    case Repo.get(Setting, @singleton_id) do
      nil ->
        default()
        |> Ecto.Changeset.change()
        |> Repo.insert!(on_conflict: :nothing)

        Repo.get!(Setting, @singleton_id)

      setting ->
        setting
    end
  end
end
