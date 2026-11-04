defmodule ChathamsWeb.Admin.StatementLive do
  @moduledoc """
  One staff member's statement, as an admin sees it: purchases by collection,
  payments, adjustments, claims and the running balance.
  """

  use Blank.Web, :live_view
  use Blank.Authorization, :statement

  alias Chathams.Reports
  alias ChathamsWeb.Money
  alias ChathamsWeb.StatementComponents

  on_mount {__MODULE__, :active_link}

  @doc false
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont, Phoenix.LiveView.Socket.t()}
  def on_mount(:active_link, _params, _session, socket) do
    {:cont,
     attach_hook(socket, :statement_active_link, :handle_params, fn _params, _uri, socket ->
       {:cont, assign(socket, :active_link, %{key: :reports})}
     end)}
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <h1 class="text-2xl font-semibold">
        {@statement.staff.first_name} {@statement.staff.last_name}
      </h1>
      <p class="text-sm text-base-content/60">Statement for {@statement.staff.sid}</p>

      <p class="text-sm">
        <span class="text-base-content/60">Balance now</span>
        <strong id="statement-balance" class="ml-2 text-lg">
          {Money.balance(@statement.balance)}
        </strong>
      </p>

      <p>
        <.link navigate={Path.join(@path_prefix, "/reports/balances")} class="link">
          Back to the balances report
        </.link>
      </p>

      <StatementComponents.statement statement={@statement} id_prefix="admin-statement" />
    </div>
    """
  end

  @impl Phoenix.LiveView
  def handle_params(%{"sid" => sid}, _uri, socket) do
    {:noreply, assign(socket, :statement, Reports.statement(sid))}
  end
end
