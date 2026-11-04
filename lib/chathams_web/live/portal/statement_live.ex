defmodule ChathamsWeb.Portal.StatementLive do
  @moduledoc """
  The signed-in staff member's statement: purchases by collection, payments,
  adjustments, claims and the running balance. It reads only their records.
  """

  use ChathamsWeb, :live_view

  import ChathamsWeb.PortalComponents, only: [balance_text: 1]

  alias Chathams.Reports
  alias ChathamsWeb.StatementComponents

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current={:statement} reminder={@reminder}>
      <section class="pt-page-head pt-rise">
        <h1 class="pt-title">Your statement</h1>
        <p class="pt-lede">
          Everything on your account, by collection, with the balance after each one.
        </p>
      </section>

      <p class="pt-card pt-rise">
        <span class="pt-small">Balance now</span>
        <strong id="statement-balance" class="pt-display">{balance_text(@statement.balance)}</strong>
      </p>

      <StatementComponents.statement statement={@statement} />
    </Layouts.app>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Your statement",
       statement: Reports.statement(socket.assigns.current_staff)
     )}
  end
end
