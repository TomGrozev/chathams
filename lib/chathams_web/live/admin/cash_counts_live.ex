defmodule ChathamsWeb.Admin.CashCountsLive do
  @moduledoc """
  The cash counts admin page.

  A cash count records cash in the box on a date and changes no balance. The
  page calls `Chathams.Ledger.record_cash_count/2`, so the counting admin and
  the audit entry come from the ledger context.
  """

  alias Chathams.Ledger
  alias Chathams.Ledger.CashCount

  use Blank.AdminPage,
    schema: CashCount,
    icon: "hero-banknotes",
    plural_name: "Cash counts",
    index_fields: [:counted_on, :amount, :counted_by],
    show_fields: [:counted_on, :amount, :counted_by, :inserted_at],
    edit_fields: [:counted_on, :amount]

  defoverridable handle_event: 3

  @impl Phoenix.LiveView
  def handle_event("save", %{"item_params" => attrs}, %{assigns: %{live_action: :new}} = socket) do
    case Ledger.record_cash_count(attrs, audit_context: socket.assigns.audit_context) do
      {:ok, _cash_count} ->
        {:noreply,
         socket
         |> put_flash(:info, "Cash count recorded successfully")
         |> push_patch(to: socket.assigns.active_link.url)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(form: to_form(changeset))
         |> put_flash(:error, changeset_message(changeset))}
    end
  end

  def handle_event("save", _params, %{assigns: %{live_action: :edit}} = socket) do
    {:noreply, put_flash(socket, :error, "Cash counts cannot be changed. Record a new count.")}
  end

  def handle_event("delete", _params, socket) do
    {:noreply, put_flash(socket, :error, "Cash counts cannot be deleted. Record a new count.")}
  end

  def handle_event(event, params, socket) do
    Blank.AdminPage.handle_event(event, params, socket)
  end

  defp changeset_message(changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{Phoenix.Naming.humanize(field)} #{message}"
    end)
  end
end
