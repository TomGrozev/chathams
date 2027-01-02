defmodule Chathams.PostingRules do
  @moduledoc """
  The ledger's posting vocabulary, defined once.

  Scan statuses that count, review states that post, and the reasons an admin
  may exclude a page are read from here by the ledger, reports, scans,
  reminders and the admin screens.
  """

  @posted_statuses ~w(posted expired)
  @posting_review_states ~w(confirmed saved)

  @exclusion_reasons [
    duplicate: {"duplicate", "Duplicate"},
    blank_page: {"blank_page", "Blank page"},
    unreadable: {"unreadable", "Unreadable"},
    other: {"other", "Other"}
  ]
  @exclusion_reason_values Enum.map(@exclusion_reasons, &elem(&1, 0))
  @exclusion_options Enum.map(@exclusion_reasons, fn {value, {_string, label}} ->
                       {label, Atom.to_string(value)}
                     end)

  @type exclusion_reason :: :duplicate | :blank_page | :unreadable | :other

  @doc "Scan statuses whose records count: posted scans and scans expired after Post."
  @spec posted_statuses() :: [String.t()]
  def posted_statuses, do: @posted_statuses

  @doc "Box review states whose amount posts."
  @spec posting_review_states() :: [String.t()]
  def posting_review_states, do: @posting_review_states

  @doc false
  defguard is_posted_status(status) when status in @posted_statuses

  @doc false
  defguard is_posting_review_state(state) when state in @posting_review_states

  @doc false
  defguard is_exclusion_reason(reason) when reason in @exclusion_reason_values

  @doc "Returns the allowed exclusion reason atoms."
  @spec exclusion_reasons() :: [exclusion_reason()]
  def exclusion_reasons, do: @exclusion_reason_values

  @doc "Returns the exclusion reason select options as `{label, value}` strings."
  @spec exclusion_options() :: [{String.t(), String.t()}]
  def exclusion_options, do: @exclusion_options

  @doc "Parses an exclusion reason atom or stored string into a reason atom."
  @spec parse_exclusion_reason(term()) :: {:ok, exclusion_reason()} | :error
  def parse_exclusion_reason(reason) when reason in @exclusion_reason_values, do: {:ok, reason}

  def parse_exclusion_reason(reason) when is_binary(reason) do
    Enum.find_value(@exclusion_reasons, :error, fn {value, {string, _label}} ->
      if string == reason, do: {:ok, value}
    end)
  end

  def parse_exclusion_reason(_reason), do: :error

  @doc "Returns the display label for an exclusion reason, or the input when unknown."
  @spec exclusion_label(term()) :: String.t()
  def exclusion_label(reason) do
    case parse_exclusion_reason(reason) do
      {:ok, value} ->
        {_string, label} = Keyword.fetch!(@exclusion_reasons, value)
        label

      :error when is_binary(reason) ->
        reason

      :error ->
        to_string(reason)
    end
  end
end
