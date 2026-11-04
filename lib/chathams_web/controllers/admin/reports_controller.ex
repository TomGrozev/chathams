defmodule ChathamsWeb.Admin.ReportsController do
  @moduledoc """
  CSV download for the four admin reports.

  Each download reads the same report and the same column definitions as the
  page, with the same date parameters, so the file holds exactly the rows the
  page shows.
  """

  use ChathamsWeb, :controller

  alias Chathams.Reports
  alias ChathamsWeb.Admin.ReportQuery
  alias ChathamsWeb.Admin.ReportTable

  plug :require_admin

  @doc """
  Sends the report named in the path as CSV, filtered by the query parameters.
  """
  @spec download(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def download(conn, %{"report" => report} = params) do
    case csv(report, params) do
      nil ->
        send_resp(conn, 404, "Unknown report")

      csv ->
        conn
        |> put_resp_content_type("text/csv")
        |> send_download({:binary, csv}, filename: "#{report}.csv")
    end
  end

  defp csv("payments", params) do
    report =
      Reports.payments(
        ReportQuery.parse_date(params["from"]),
        ReportQuery.parse_date(params["to"])
      )

    ReportTable.payments_csv(
      ReportTable.payments(report.payments),
      ReportTable.cash_counts(report.cash_counts)
    )
  end

  defp csv(report, params) do
    case table(report, params) do
      nil -> nil
      table -> ReportTable.csv(table)
    end
  end

  defp table("balances", params) do
    ReportTable.balances(Reports.balances(ReportQuery.parse_date(params["as_of"])))
  end

  defp table("collections", params) do
    ReportTable.collections(
      Reports.collections(
        ReportQuery.parse_date(params["from"]),
        ReportQuery.parse_date(params["to"])
      )
    )
  end

  defp table("adjustments", params) do
    report =
      Reports.adjustments(
        ReportQuery.parse_date(params["from"]),
        ReportQuery.parse_date(params["to"])
      )

    ReportTable.adjustments(report.adjustments)
  end

  defp table(_report, _params), do: nil

  defp require_admin(conn, _opts) do
    if Blank.Authorization.can?(conn.assigns.current_user, :read, %Blank.Scope{
         resource_type: :admin_panel
       }) do
      conn
    else
      conn
      |> put_flash(:error, "You are not authorized to access this page.")
      |> redirect(to: "/")
      |> halt()
    end
  end
end
