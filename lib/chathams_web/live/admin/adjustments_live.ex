defmodule ChathamsWeb.Admin.AdjustmentsLive do
  @moduledoc """
  The adjustments admin page.

  An adjustment adds to or takes from a balance with a required reason. The
  page calls `Chathams.Ledger.record_adjustment/2`, so the entering admin, the
  signed amount and the audit entry all come from the ledger context. A
  recorded adjustment is never edited or deleted here.
  """

  alias Chathams.Ledger
  alias Chathams.Ledger.Adjustment

  use Blank.AdminPage,
    schema: Adjustment,
    icon: "hero-adjustments-horizontal",
    index_fields: [:entry_date, :staff_sid, :amount, :reason, :entered_by],
    show_fields: [:entry_date, :staff_sid, :amount, :reason, :entered_by, :inserted_at],
    edit_fields: [:entry_date, :staff_sid, :amount, :reason]

  defoverridable handle_event: 3

  @impl Phoenix.LiveView
  def handle_event("save", %{"item_params" => attrs}, %{assigns: %{live_action: :new}} = socket) do
    case Ledger.record_adjustment(attrs, audit_context: socket.assigns.audit_context) do
      {:ok, _adjustment} ->
        {:noreply,
         socket
         |> put_flash(:info, "Adjustment recorded successfully")
         |> push_patch(to: socket.assigns.active_link.url)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(form: to_form(changeset))
         |> put_flash(:error, changeset_message(changeset))}
    end
  end

  def handle_event("save", _params, %{assigns: %{live_action: :edit}} = socket) do
    {:noreply,
     put_flash(socket, :error, "Adjustments cannot be changed. Record a new adjustment.")}
  end

  def handle_event("delete", _params, socket) do
    {:noreply,
     put_flash(socket, :error, "Adjustments cannot be deleted. Record a new adjustment.")}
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
