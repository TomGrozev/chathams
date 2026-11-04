defmodule ChathamsWeb.Admin.PaymentsLive do
  @moduledoc """
  The payments admin page.

  A payment is recorded by hand when money arrived outside a ledger sheet. The
  page calls `Chathams.Ledger.record_payment/2`, so the recording admin, the
  validation and the audit entry all come from the ledger context. A payment
  from a posted scan is corrected on that scan; a hand-recorded payment is
  never edited or deleted here. Use an adjustment instead.
  """

  alias Chathams.Ledger
  alias Chathams.Ledger.Payment

  use Blank.AdminPage,
    schema: Payment,
    icon: "hero-banknotes",
    index_fields: [:received_on, :staff_sid, :amount, :method, :recorded_by],
    show_fields: [:received_on, :staff_sid, :amount, :method, :recorded_by, :inserted_at],
    edit_fields: [:received_on, :staff_sid, :amount, :method]

  defoverridable handle_event: 3

  @impl Phoenix.LiveView
  def handle_event("save", %{"item_params" => attrs}, %{assigns: %{live_action: :new}} = socket) do
    case Ledger.record_payment(attrs, audit_context: socket.assigns.audit_context) do
      {:ok, _payment} ->
        {:noreply,
         socket
         |> put_flash(:info, "Payment recorded successfully")
         |> push_patch(to: socket.assigns.active_link.url)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(form: to_form(changeset))
         |> put_flash(:error, changeset_message(changeset))}
    end
  end

  def handle_event("save", _params, %{assigns: %{live_action: :edit}} = socket) do
    {:noreply, put_flash(socket, :error, "Payments cannot be changed. Record an adjustment.")}
  end

  def handle_event("delete", _params, socket) do
    {:noreply, put_flash(socket, :error, "Payments cannot be deleted. Record an adjustment.")}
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
