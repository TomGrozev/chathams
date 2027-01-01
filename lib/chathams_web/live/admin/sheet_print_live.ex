defmodule ChathamsWeb.Admin.SheetPrintLive do
  @moduledoc """
  The ledger sheet print page.

  The page skips Blank's admin layout so the browser prints only the sheets.
  The controls and the way back to the admin pages show on screen only.
  """

  use ChathamsWeb, :live_view
  use Blank.Authorization, :sheet

  alias Chathams.Accounts
  alias Chathams.Settings
  alias Chathams.Sheet

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    extra = 0

    {:ok,
     socket
     |> assign(:settings, Settings.get())
     |> assign(:extra_blank_sheets, extra)
     |> assign(:pages, build_pages(extra))
     |> assign(:form, to_form(%{"extra_blank_sheets" => Integer.to_string(extra)}, as: :print)),
     layout: false}
  end

  @impl Phoenix.LiveView
  def handle_event("change-extra", %{"print" => %{"extra_blank_sheets" => value}}, socket) do
    extra = parse_extra(value)

    {:noreply,
     socket
     |> assign(:extra_blank_sheets, extra)
     |> assign(:pages, build_pages(extra))}
  end

  def handle_event("print", _params, socket) do
    {:noreply, push_event(socket, "print", %{})}
  end

  defp build_pages(extra) do
    Accounts.list_staff()
    |> Sheet.pages(extra_blank_sheets: extra)
  end

  defp parse_extra(value) when is_binary(value) do
    case Integer.parse(value) do
      {extra, ""} when extra >= 0 and extra <= 50 -> extra
      _ -> 0
    end
  end

  defp parse_extra(value) when is_integer(value) and value >= 0 and value <= 50, do: value
  defp parse_extra(_), do: 0

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <div id="sheet-print" phx-hook=".PrintSheet">
      <div id="sheet-print-controls" class="mx-auto max-w-7xl p-6 print:hidden">
        <.header>
          Print ledger sheets
          <:subtitle>Choose how many blank sheets follow the staff pages, then print.</:subtitle>
          <:actions>
            <.button navigate={Path.join(@path_prefix, "/home")}>Back to admin home</.button>
          </:actions>
        </.header>

        <.form for={@form} id="sheet-print-form" phx-change="change-extra">
          <.input
            field={@form[:extra_blank_sheets]}
            type="number"
            min="0"
            max="50"
            label="Extra blank sheets"
          />
        </.form>

        <.button id="print-sheets" phx-click="print" variant="primary">Print</.button>
      </div>

      <div class="ledger-preview">
        <ChathamsWeb.SheetComponents.ledger_sheet
          pages={@pages}
          settings={@settings}
          id="ledger-sheet-print"
        />
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".PrintSheet">
        export default {
          mounted() {
            this.handleEvent("print", () => window.print())
          }
        }
      </script>
    </div>
    """
  end
end
