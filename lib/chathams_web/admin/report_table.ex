defmodule ChathamsWeb.Admin.ReportTable do
  @moduledoc false

  # Builds the table an admin report page and its CSV download both show, so
  # the CSV always holds exactly the rows on the page: the columns and their
  # order are defined once, here. A cell is text, or a map with `:text` and an
  # optional `:href` for the page; the CSV always takes the text.

  alias ChathamsWeb.Money

  @type cell :: String.t() | %{text: String.t(), href: String.t() | nil}
  @type row :: %{cells: [cell()], tone: nil | :warn}
  @type t :: %{columns: [String.t()], rows: [row()]}

  @doc "The Balances report table."
  @spec balances([map()], String.t() | nil) :: t()
  def balances(rows, path_prefix \\ nil) do
    %{
      columns: ["SID", "Name", "Balance", "Active", "Above limit"],
      rows:
        Enum.map(rows, fn row ->
          %{
            tone: row.above_limit && :warn,
            cells: [
              sid_cell(row.staff.sid, path_prefix),
              staff_name(row.staff),
              Money.balance(row.balance),
              yes_no(row.active),
              yes_no(row.above_limit)
            ]
          }
        end)
    }
  end

  @doc "The Collections report table."
  @spec collections([map()]) :: t()
  def collections(rows) do
    %{
      columns: ["Collected on", "Scans", "Purchases", "Total"],
      rows:
        Enum.map(rows, fn row ->
          %{
            tone: nil,
            cells: [
              Date.to_iso8601(row.collected_on),
              Integer.to_string(row.scans),
              Integer.to_string(row.purchases),
              Money.format(row.total)
            ]
          }
        end)
    }
  end

  @doc "The Payments report table."
  @spec payments([map()]) :: t()
  def payments(rows) do
    %{
      columns: ["Received on", "SID", "Name", "Method", "Amount"],
      rows:
        Enum.map(rows, fn payment ->
          %{
            tone: nil,
            cells: [
              Date.to_iso8601(payment.received_on),
              payment.staff_sid,
              staff_name(payment.staff),
              method(payment.method),
              Money.format(payment.amount)
            ]
          }
        end)
    }
  end

  @doc "The cash reconciliation table on the Payments page."
  @spec cash_counts([map()]) :: t()
  def cash_counts(rows) do
    %{
      columns: ["Counted on", "Cash counted", "Cash paid since previous count", "Difference"],
      rows:
        Enum.map(rows, fn row ->
          %{
            tone: nil,
            cells: [
              Date.to_iso8601(row.cash_count.counted_on),
              Money.format(row.cash_count.amount),
              Money.format(row.cash_since_previous),
              Money.difference(row.difference)
            ]
          }
        end)
    }
  end

  @doc "The Adjustments report table."
  @spec adjustments([map()]) :: t()
  def adjustments(rows) do
    %{
      columns: ["Entry date", "SID", "Name", "Amount", "Reason"],
      rows:
        Enum.map(rows, fn adjustment ->
          %{
            tone: nil,
            cells: [
              Date.to_iso8601(adjustment.entry_date),
              adjustment.staff_sid,
              staff_name(adjustment.staff),
              Money.balance(adjustment.amount),
              adjustment.reason
            ]
          }
        end)
    }
  end

  @doc "Encodes a table as CSV with its column names as the header row."
  @spec csv(t()) :: binary()
  def csv(%{columns: columns, rows: rows}) do
    [columns | cells(rows)]
    |> CSV.encode()
    |> Enum.join()
  end

  @doc """
  Encodes the Payments report as CSV: the payment rows first, then the cash
  counts the page shows under them, each with its own header.
  """
  @spec payments_csv(t(), t()) :: binary()
  def payments_csv(payments, %{rows: []}), do: csv(payments)

  def payments_csv(%{columns: columns, rows: rows}, %{columns: cash_columns, rows: cash_rows}) do
    [columns | cells(rows)]
    |> Kernel.++([["Cash counts"], cash_columns | cells(cash_rows)])
    |> CSV.encode()
    |> Enum.join()
  end

  @doc "The text of a cell, for a page or the CSV."
  @spec text(cell()) :: String.t()
  def text(%{text: text}), do: text
  def text(text) when is_binary(text), do: text

  defp cells(rows), do: Enum.map(rows, fn row -> Enum.map(row.cells, &text/1) end)

  defp sid_cell(sid, nil), do: sid
  defp sid_cell(sid, prefix), do: %{text: sid, href: Path.join(prefix, "/statements/#{sid}")}

  defp staff_name(staff) do
    staff.full_name || String.trim("#{staff.first_name} #{staff.last_name}")
  end

  defp yes_no(true), do: "Yes"
  defp yes_no(false), do: "No"

  defp method("cash"), do: "Cash"
  defp method("bank_transfer"), do: "Bank transfer"
  defp method(other), do: other
end
