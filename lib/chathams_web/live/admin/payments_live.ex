defmodule ChathamsWeb.Admin.PaymentsLive do
  @moduledoc """
  The payments admin page.

  A payment is recorded by hand when money arrived outside a ledger sheet. The
  page calls `Chathams.Ledger.record_payment/2`, so the recording admin, the
  validation and the audit entry all come from the ledger context. A payment
  from a posted scan is corrected on that scan; a hand-recorded payment is
  never edited or deleted here. Use an adjustment instead.
  """

  alias Chathams.Claims
  alias Chathams.Ledger
  alias Chathams.Ledger.Payment
  alias Chathams.Money

  use Blank.AdminPage,
    schema: Payment,
    icon: "hero-banknotes",
    index_fields: [:received_on, :staff_sid, :amount, :method, :recorded_by],
    show_fields: [:received_on, :staff_sid, :amount, :method, :recorded_by, :inserted_at],
    edit_fields: [:received_on, :staff_sid, :amount, :method]

  defoverridable render: 1, handle_event: 3

  @impl Phoenix.LiveView
  def render(%{live_action: :new} = assigns) do
    assigns = assign(assigns, :pending_claims, pending_claims(assigns))

    ~H"""
    {Blank.AdminPage.admin_edit(assigns)}

    <section :if={@pending_claims != []} id="claim-offer" class="mt-8 flex flex-col gap-4">
      <.header>
        Pending payment claims
        <:subtitle>
          This staff member has a pending claim. Confirming the claim instead of recording a new
          payment uses the amount and date above, so one transfer is not counted twice.
        </:subtitle>
      </.header>

      <div
        :for={claim <- @pending_claims}
        id={"claim-offer-#{claim.id}"}
        class="card bg-base-200 p-4 flex flex-col gap-2"
      >
        <p>
          A claim of {Money.format(claim.amount)} paid on {Calendar.strftime(
            claim.paid_on,
            "%-d %B %Y"
          )}
          <span :if={claim.note}>: {claim.note}</span>
        </p>
        <.button phx-click="confirm_claim" phx-value-claim-id={claim.id} variant="primary">
          Confirm this claim instead
        </.button>
      </div>
    </section>
    """
  end

  def render(assigns), do: Blank.AdminPage.render(assigns)

  @impl Phoenix.LiveView
  def handle_event("confirm_claim", %{"claim-id" => id}, socket) do
    params = socket.assigns.form.params

    case Claims.confirm_claim(
           id,
           %{
             amount: Map.get(params, "amount"),
             received_on: Map.get(params, "received_on")
           },
           audit_context: socket.assigns.audit_context
         ) do
      {:ok, _claim} ->
        {:noreply,
         socket
         |> put_flash(:info, "Pending payment claim confirmed instead of recording a payment")
         |> push_patch(to: socket.assigns.active_link.url)}

      {:error, :not_pending} ->
        {:noreply, put_flash(socket, :error, "That claim has already been decided.")}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "That claim was not found.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, changeset_message(changeset))}
    end
  end

  @impl Phoenix.LiveView
  def handle_event("save", %{"item_params" => attrs}, %{assigns: %{live_action: :new}} = socket) do
    attrs = Map.take(attrs, ["staff_sid", "amount", "method", "received_on"])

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

  defp pending_claims(%{form: %Phoenix.HTML.Form{params: params}}) when is_map(params) do
    cond do
      Map.get(params, "method") != "bank_transfer" ->
        []

      Map.get(params, "staff_sid") in [nil, ""] ->
        []

      true ->
        Claims.pending_claims(Map.get(params, "staff_sid"))
    end
  end

  defp pending_claims(_assigns), do: []

  defp changeset_message(changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{Phoenix.Naming.humanize(field)} #{message}"
    end)
  end
end
