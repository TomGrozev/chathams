defmodule ChathamsWeb.Admin.SheetPrintLive do
  @moduledoc false

  use ChathamsWeb, :live_view
  use Blank.Authorization, :sheet

  alias Chathams.Accounts
  alias Chathams.Settings
  alias Chathams.Sheet

  on_mount {__MODULE__, :active_link}

  @doc false
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont, Phoenix.LiveView.Socket.t()}
  def on_mount(:active_link, _params, _session, socket) do
    # Blank.Nav only assigns an active link for registered admin pages. This
    # route is a LiveView inside the admin block, so give the layout a keyless
    # link after Blank's own hook runs.
    {:cont,
     attach_hook(socket, :sheet_print_active_link, :handle_params, fn _params, _uri, socket ->
       {:cont, assign(socket, :active_link, %{key: :sheet_print})}
     end)}
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    extra = 0

    {:ok,
     socket
     |> assign(:settings, Settings.get())
     |> assign(:extra_blank_sheets, extra)
     |> assign(:pages, build_pages(extra))
     |> assign(:form, to_form(%{"extra_blank_sheets" => Integer.to_string(extra)}, as: :print)),
     layout: {Blank.LayoutView, :admin}}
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
    <div id="sheet-print">
      <.header>
        Print ledger sheets
        <:subtitle>Choose how many blank sheets follow the staff pages, then print.</:subtitle>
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

      <.button id="print-sheets" phx-click="print" class="mt-4">Print</.button>

      <div class="ledger-preview mt-6">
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
