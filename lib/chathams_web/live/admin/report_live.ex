defmodule ChathamsWeb.Admin.ReportLive do
  @moduledoc """
  The four admin reports on one page: Balances, Collections, Payments and
  Adjustments.

  The report and its date filter live in the URL, so a filtered report can be
  bookmarked and the CSV download can be built from the same parameters. The
  page and the CSV both read the same report rows and the same column
  definitions, so the file holds exactly what the page shows.
  """

  use Blank.Web, :live_view
  use Blank.Authorization, :report

  alias Chathams.Clock
  alias Chathams.Money
  alias Chathams.Reports
  alias ChathamsWeb.Admin.ReportQuery
  alias ChathamsWeb.Admin.ReportTable

  on_mount {__MODULE__, :active_link}

  @doc false
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont, Phoenix.LiveView.Socket.t()}
  def on_mount(:active_link, _params, _session, socket) do
    # Blank.Nav only assigns an active link for registered admin pages. This
    # route is a LiveView inside the admin block, so give the layout a keyless
    # link after Blank's own hook runs.
    {:cont,
     attach_hook(socket, :report_active_link, :handle_params, fn _params, _uri, socket ->
       {:cont, assign(socket, :active_link, %{key: :reports})}
     end)}
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.header>{@title}</.header>

      <nav class="flex flex-wrap gap-2" aria-label="Reports">
        <.link
          :for={{report, label} <- @reports}
          id={"report-nav-#{report}"}
          patch={report_path(@path_prefix, report, empty_filters(report))}
          class={[
            "rounded-md px-3 py-1.5 text-sm font-medium",
            report == @report && "bg-primary text-primary-content",
            report != @report && "bg-base-200 text-base-content/70 hover:bg-base-300"
          ]}
        >
          {label}
        </.link>
      </nav>

      <.form
        for={@form}
        id="report-filter"
        phx-change="filter"
        phx-submit="filter"
        class="flex flex-wrap items-end gap-3"
      >
        <.input
          :for={{field, label} <- @filter_fields}
          field={@form[field]}
          type="date"
          label={label}
        />
        <.button type="submit" class="btn btn-primary btn-sm">Show</.button>
        <a id="download-csv" href={csv_path(@path_prefix, @report, @filters)} class="btn btn-sm">
          Download CSV
        </a>
      </.form>

      <p :if={@description} class="text-sm text-base-content/60">{@description}</p>

      <div :if={@totals} id="report-totals" class="flex flex-wrap gap-4 rounded-lg bg-base-200 p-4">
        <p :for={{label, amount} <- @totals} class="text-sm">
          <span class="text-base-content/60">{label}</span>
          <strong class="ml-1">{amount}</strong>
        </p>
      </div>

      <p :if={@table.rows == []} id="report-empty" class="text-sm text-base-content/60">
        Nothing in this report for these dates.
      </p>

      <table :if={@table.rows != []} id="report-table" class="w-full text-left text-sm">
        <thead>
          <tr class="border-b border-base-300">
            <th :for={column <- @table.columns} class="px-2 py-2 font-semibold">{column}</th>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={row <- @table.rows}
            data-role="report-row"
            class={["border-b border-base-200", row.tone == :warn && "bg-warning/10"]}
          >
            <td :for={cell <- row.cells} class="px-2 py-2">
              <%= case cell do %>
                <% %{text: text, href: href} when is_binary(href) -> %>
                  <.link navigate={href} class="link">{text}</.link>
                <% %{text: text} -> %>
                  {text}
                <% text -> %>
                  {text}
              <% end %>
            </td>
          </tr>
        </tbody>
      </table>

      <div :if={@cash_table && @cash_table.rows != []} id="cash-counts">
        <h2 class="mb-2 mt-6 text-lg font-semibold">Cash counts</h2>
        <p class="mb-3 text-sm text-base-content/60">
          Each cash count against the cash payments since the previous count.
        </p>
        <table id="cash-count-table" class="w-full text-left text-sm">
          <thead>
            <tr class="border-b border-base-300">
              <th :for={column <- @cash_table.columns} class="px-2 py-2 font-semibold">
                {column}
              </th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={row <- @cash_table.rows}
              data-role="cash-count-row"
              class="border-b border-base-200"
            >
              <td :for={cell <- row.cells} class="px-2 py-2">{cell}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :reports, Reports.reports())}
  end

  @impl Phoenix.LiveView
  def handle_params(params, _uri, socket) do
    report = params["report"]

    {:noreply,
     socket
     |> assign(:report, report)
     |> assign_report(report, params)
     |> assign_form()}
  end

  @impl Phoenix.LiveView
  def handle_event("filter", %{"filters" => filters}, socket) do
    {:noreply,
     push_patch(socket,
       to: report_path(socket.assigns.path_prefix, socket.assigns.report, filters)
     )}
  end

  defp assign_report(socket, "balances", params) do
    filters = %{"as_of" => params["as_of"] || Date.to_iso8601(Clock.today())}
    rows = Reports.balances(ReportQuery.parse_date(filters["as_of"]))

    assign(socket,
      title: "Balances",
      description:
        "Every staff member with a balance, highest first. Staff above the reminder limit are highlighted.",
      filter_fields: [{"as_of", "As of"}],
      filters: filters,
      table: ReportTable.balances(rows, socket.assigns.path_prefix),
      cash_table: nil,
      totals: nil
    )
  end

  defp assign_report(socket, "collections", params) do
    filters = %{"from" => params["from"] || "", "to" => params["to"] || ""}

    rows =
      Reports.collections(
        ReportQuery.parse_date(filters["from"]),
        ReportQuery.parse_date(filters["to"])
      )

    assign(socket,
      title: "Collections",
      description: "Shop takings for each collection. Excluded pages count nothing.",
      filter_fields: [{"from", "From"}, {"to", "To"}],
      filters: filters,
      table: ReportTable.collections(rows),
      cash_table: nil,
      totals: nil
    )
  end

  defp assign_report(socket, "payments", params) do
    filters = %{"from" => params["from"] || "", "to" => params["to"] || ""}

    report =
      Reports.payments(
        ReportQuery.parse_date(filters["from"]),
        ReportQuery.parse_date(filters["to"])
      )

    assign(socket,
      title: "Payments",
      description:
        "Payments received in the range, then each cash count against the cash paid since the previous count.",
      filter_fields: [{"from", "From"}, {"to", "To"}],
      filters: filters,
      table: ReportTable.payments(report.payments),
      cash_table: ReportTable.cash_counts(report.cash_counts),
      totals: [
        {"Cash", Money.format(report.totals.cash)},
        {"Bank transfer", Money.format(report.totals.bank_transfer)},
        {"Total", Money.format(report.totals.all)}
      ]
    )
  end

  defp assign_report(socket, "adjustments", params) do
    filters = %{"from" => params["from"] || "", "to" => params["to"] || ""}

    report =
      Reports.adjustments(
        ReportQuery.parse_date(filters["from"]),
        ReportQuery.parse_date(filters["to"])
      )

    assign(socket,
      title: "Adjustments",
      description: "Amounts added to or taken from balances in the range.",
      filter_fields: [{"from", "From"}, {"to", "To"}],
      filters: filters,
      table: ReportTable.adjustments(report.adjustments),
      cash_table: nil,
      totals: [{"Total", Money.balance(report.total)}]
    )
  end

  defp assign_report(socket, _unknown, _params) do
    socket
    |> put_flash(:error, "That report does not exist.")
    |> push_navigate(to: Path.join(socket.assigns.path_prefix, "/home"))
  end

  defp report_path(prefix, report, filters) do
    query =
      filters
      |> Enum.reject(fn {_field, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    path = Path.join(prefix, "/reports/#{report}")
    if query == "", do: path, else: path <> "?" <> query
  end

  defp csv_path(prefix, report, filters) do
    query =
      filters
      |> Enum.reject(fn {_field, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    path = Path.join(prefix, "/reports/#{report}/csv")
    if query == "", do: path, else: path <> "?" <> query
  end

  defp empty_filters("balances"), do: %{"as_of" => Date.to_iso8601(Clock.today())}
  defp empty_filters(_report), do: %{}

  defp assign_form(%{assigns: %{filters: filters}} = socket) do
    assign(socket, :form, to_form(filters, as: "filters"))
  end

  defp assign_form(socket), do: socket
end
