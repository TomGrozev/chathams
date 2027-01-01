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
    {:ok,
     socket
     |> assign(:settings, Settings.get())
     |> assign(:pages, build_pages(0))
     |> assign(:form, to_form(%{"extra_blank_sheets" => "0"}, as: :print)), layout: false}
  end

  @impl Phoenix.LiveView
  def handle_event(
        "change-extra",
        %{"print" => %{"extra_blank_sheets" => value} = params},
        socket
      ) do
    case parse_extra(value) do
      {:ok, extra} ->
        {:noreply,
         socket
         |> assign(:pages, build_pages(extra))
         |> assign(:form, to_form(params, as: :print))}

      {:error, message} ->
        errors = [extra_blank_sheets: {message, []}]
        {:noreply, assign(socket, :form, to_form(params, as: :print, errors: errors))}
    end
  end

  # A click can arrive before the browser has disabled the button.
  def handle_event("print", _params, %{assigns: %{form: %{errors: [_ | _]}}} = socket) do
    {:noreply, socket}
  end

  def handle_event("print", _params, socket) do
    {:noreply, push_event(socket, "print", %{})}
  end

  defp build_pages(extra) do
    Accounts.list_staff()
    |> Sheet.pages(extra_blank_sheets: extra)
  end

  defp parse_extra(value) do
    case Integer.parse(value) do
      {extra, ""} when extra in 0..50 -> {:ok, extra}
      _ -> {:error, "must be a whole number from 0 to 50"}
    end
  end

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

        <.form
          for={@form}
          id="sheet-print-form"
          phx-change="change-extra"
          phx-submit="change-extra"
        >
          <.input
            field={@form[:extra_blank_sheets]}
            type="number"
            min="0"
            max="50"
            label="Extra blank sheets"
          />
        </.form>

        <.button id="print-sheets" phx-click="print" variant="primary" disabled={@form.errors != []}>
          Print
        </.button>
      </div>

      <div class={["ledger-preview", @form.errors != [] && "print:hidden"]}>
        <ChathamsWeb.SheetComponents.ledger_sheet
          pages={@pages}
          settings={@settings}
          id="ledger-sheet-print"
        />
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".PrintSheet">
        export default {
          mounted() {
            // Printing before the sheet fonts arrive would leave their text out.
            this.handleEvent("print", () => document.fonts.ready.then(() => window.print()))
          }
        }
      </script>
    </div>
    """
  end
end
