defmodule ChathamsWeb.DuplicateCompareHost do
  @moduledoc """
  A minimal LiveView around the duplicate compare component, for tests.

  The review screen renders the same component inside its duplicate flag card.
  """

  use ChathamsWeb, :live_view

  alias Blank.Audit.AuditLog
  alias Chathams.Ledger
  alias Chathams.Scans

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <.live_component
      module={ChathamsWeb.Admin.DuplicateCompare}
      id="duplicate-compare"
      scan={@scan}
      duplicate={@duplicate}
      audit_context={@audit_context}
    />
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    scan = Scans.get_scan_with_pages!(session["scan_id"])
    duplicate = Enum.find_value(Ledger.list_flags(scan), & &1.duplicate)

    {:ok, assign(socket, scan: scan, duplicate: duplicate, audit_context: AuditLog.system())}
  end

  # The component tells its parent which flag was decided; the host only needs
  # to accept the message so the test process does not log an unknown message.
  @impl Phoenix.LiveView
  def handle_info({:duplicate_decided, _flag}, socket), do: {:noreply, socket}
end
