defmodule Chathams.Clock do
  @moduledoc """
  The one place that answers "what is today?".

  Retention and reminders settle on a calendar date, so they read it here
  instead of the wall clock. A test moves the date with
  `config :chathams, Chathams.Clock, today: ~D[2030-01-15]`; every other
  environment uses today's date in the configured time zone.
  """

  @doc """
  Returns today's date, or the date a test has moved it to.
  """
  @spec today() :: Date.t()
  def today do
    case Keyword.get(config(), :today) do
      %Date{} = today -> today
      nil -> DateTime.now!(zone()) |> DateTime.to_date()
    end
  end

  @doc """
  Returns the configured IANA time zone.

  Oban runs the daily jobs in this zone, so date boundaries use it too.
  """
  @spec zone() :: String.t()
  def zone, do: Application.get_env(:chathams, :time_zone, "Etc/UTC")

  defp config, do: Application.get_env(:chathams, __MODULE__, [])
end
