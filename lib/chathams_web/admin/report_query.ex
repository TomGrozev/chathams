defmodule ChathamsWeb.Admin.ReportQuery do
  @moduledoc false

  # Shared by the report page and its CSV download so both read the same date
  # parameters the same way. A value that is not an ISO date means no filter.

  @doc "Turns an ISO date parameter into a date, or nil for blank or invalid."
  @spec parse_date(String.t() | nil) :: Date.t() | nil
  def parse_date(nil), do: nil
  def parse_date(""), do: nil

  def parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _reason} -> nil
    end
  end
end
