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

  @payment_fields [
    {"staff_sid", :staff_sid},
    {"amount", :amount},
    {"method", :method},
    {"received_on", :received_on}
  ]

  @impl Phoenix.LiveView
  def render(%{live_action: :new} = assigns) do
    assigns = assign(assigns, :pending_claims, pending_claims(assigns))

    ~H"""
    {Blank.AdminPage.admin_edit(assigns)}

    <section :if={@pending_claims != []} id="claim-offer" class="mt-8 flex flex-col gap-4">
      <.header>
        Pending payment claims
        <:subtitle>
          This staff member has a pending claim. Confirming the claim with this payment uses the
          amount and date above, so one payment is not counted twice. Otherwise record this as a
          separate payment.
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

      <.button id="record-separate" phx-click="save-separate" variant="neutral">
        Record a separate payment
      </.button>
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
         |> assign(:claim_question, nil)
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

  def handle_event("validate", params, socket) do
    {:noreply, socket} = Blank.AdminPage.handle_event("validate", params, socket)
    {:noreply, assign(socket, :claim_question, nil)}
  end

  def handle_event("save", %{"item_params" => attrs}, %{assigns: %{live_action: :new}} = socket) do
    attrs = payment_attrs(attrs)

    case pending_claims_for(attrs["staff_sid"]) do
      [] ->
        save_payment(socket, attrs)

      claims ->
        {:noreply,
         socket
         |> assign(
           :form,
           to_form(Blank.Context.change(socket.assigns.item, :new, attrs), as: :item_params)
         )
         |> assign(:claim_question, claims)
         |> put_flash(
           :error,
           "This staff member has a pending payment claim. Confirm the claim instead or record a separate payment."
         )}
    end
  end

  def handle_event("save-separate", _params, %{assigns: %{live_action: :new}} = socket) do
    save_payment(socket, payment_attrs(socket.assigns.form.params))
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

  defp save_payment(socket, attrs) do
    case Ledger.record_payment(attrs, audit_context: socket.assigns.audit_context) do
      {:ok, _payment} ->
        {:noreply,
         socket
         |> assign(:claim_question, nil)
         |> put_flash(:info, "Payment recorded successfully")
         |> push_patch(to: socket.assigns.active_link.url)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(form: to_form(changeset))
         |> put_flash(:error, changeset_message(changeset))}
    end
  end

  defp pending_claims(assigns) do
    case Map.get(assigns, :claim_question) do
      claims when is_list(claims) ->
        claims

      _ ->
        case assigns do
          %{form: %Phoenix.HTML.Form{params: params}} when is_map(params) ->
            pending_claims_for(Map.get(params, "staff_sid") || Map.get(params, :staff_sid))

          _ ->
            []
        end
    end
  end

  defp pending_claims_for(sid) when sid in [nil, ""], do: []
  defp pending_claims_for(sid), do: Claims.pending_claims(sid)

  defp payment_attrs(params) when is_map(params) do
    Map.new(@payment_fields, fn {key, atom} ->
      {key, Map.get(params, key) || Map.get(params, atom)}
    end)
  end

  defp changeset_message(changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{Phoenix.Naming.humanize(field)} #{message}"
    end)
  end
end
