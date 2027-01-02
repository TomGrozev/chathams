defmodule ChathamsWeb.Portal.ClaimsLive do
  @moduledoc """
  The portal claims page: the bank details, a form to claim a bank transfer,
  and the staff member's claims with their state.

  A claim changes no balance by itself. An admin confirms it on the payment
  claims page, which creates the payment. A staff member may cancel their own
  pending claim and sees the reason when an admin rejects one.
  """
  use ChathamsWeb, :live_view

  import ChathamsWeb.PortalComponents

  alias Chathams.Claims
  alias Chathams.Clock
  alias Chathams.Reminders
  alias Chathams.Settings

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current={:claims} reminder={@reminder}>
      <section class="pt-page-head pt-rise">
        <h1 class="pt-title">Your claims</h1>
        <p class="pt-lede">
          Tell an admin about a bank transfer. It counts once an admin confirms it.
        </p>
      </section>

      <section id="payment-details" class="pt-card pt-rise" aria-labelledby="payment-details-title">
        <h2 id="payment-details-title" class="pt-section-title">How to pay</h2>
        <p class="pt-lede pt-linebreaks">{@bank_details}</p>
        <p class="pt-small">
          Use your sid, <strong id="payment-reference">{@current_staff.sid}</strong>, as the payment
          reference.
        </p>
      </section>

      <section id="claim-form-card" class="pt-card pt-rise" aria-labelledby="claim-form-title">
        <h2 id="claim-form-title" class="pt-section-title">Claim a bank transfer</h2>
        <.form for={@form} as={:claim} id="claim-form" phx-submit="claim" class="pt-form">
          <.input
            field={@form[:amount]}
            type="text"
            label="Amount"
            inputmode="decimal"
            autocomplete="off"
            class="pt-input"
          />
          <.input field={@form[:paid_on]} type="date" label="Date paid" class="pt-input" />
          <.input
            field={@form[:note]}
            type="textarea"
            label="Note (optional)"
            rows="2"
            class="pt-input"
          />
          <.button class="pt-button" phx-disable-with="Sending...">Send claim</.button>
        </.form>
      </section>

      <section id="claims-list" aria-labelledby="claims-title">
        <div class="pt-section-head">
          <h2 id="claims-title" class="pt-section-title">Your claims</h2>
        </div>

        <p :if={@claims == []} id="no-claims" class="pt-empty">
          No claims yet. A claim you send shows here.
        </p>

        <article
          :for={claim <- @claims}
          id={"claim-#{claim.id}"}
          class="pt-card pt-claim pt-rise"
        >
          <header class="pt-receipt-head">
            <span class="pt-receipt-date">{date(claim.paid_on)}</span>
            <span id={"claim-#{claim.id}-status"} class={["pt-chip", status_class(claim.status)]}>
              {status_label(claim.status)}
            </span>
          </header>

          <div class="pt-line">
            <span class="pt-what">Bank transfer</span>
            <span class="pt-amount">{money(claim.amount)}</span>
          </div>

          <p :if={claim.note} class="pt-small">{claim.note}</p>

          <p :if={claim.status == "rejected"} id={"claim-#{claim.id}-reason"} class="pt-claim-reason">
            {claim.rejection_reason}
          </p>

          <button
            :if={claim.status == "pending"}
            id={"cancel-claim-#{claim.id}"}
            phx-click="cancel"
            phx-value-id={claim.id}
            data-confirm="Cancel this claim?"
            class="pt-button is-quiet"
          >
            Cancel claim
          </button>
        </article>
      </section>
    </Layouts.app>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Your claims",
       claims: Claims.list_claims(socket.assigns.current_staff),
       bank_details: Settings.get(:bank_details),
       form: new_form()
     )}
  end

  @impl Phoenix.LiveView
  def handle_event("claim", %{"claim" => attrs}, socket) do
    case Claims.create_claim(socket.assigns.current_staff, attrs) do
      {:ok, _claim} ->
        {:noreply,
         socket
         |> put_flash(:info, "Claim sent. An admin will confirm it.")
         |> assign(claims: Claims.list_claims(socket.assigns.current_staff), form: new_form())
         |> assign(reminder: Reminders.current(socket.assigns.current_staff))}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :claim))}
    end
  end

  def handle_event("cancel", %{"id" => id}, socket) do
    case Claims.cancel_claim(socket.assigns.current_staff, id) do
      {:ok, _claim} ->
        {:noreply,
         socket
         |> put_flash(:info, "Claim cancelled.")
         |> assign(claims: Claims.list_claims(socket.assigns.current_staff))
         |> assign(reminder: Reminders.current(socket.assigns.current_staff))}

      {:error, :not_pending} ->
        {:noreply, put_flash(socket, :error, "That claim has already been decided.")}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "That claim was not found.")}
    end
  end

  defp new_form do
    to_form(%{"paid_on" => Date.to_iso8601(Clock.today())}, as: :claim)
  end

  defp status_label("pending"), do: "Pending"
  defp status_label("confirmed"), do: "Confirmed"
  defp status_label("rejected"), do: "Rejected"
  defp status_label("cancelled"), do: "Cancelled"

  defp status_class("pending"), do: "is-pending"
  defp status_class("confirmed"), do: "is-confirmed"
  defp status_class("rejected"), do: "is-rejected"
  defp status_class("cancelled"), do: "is-cancelled"

  defp date(date), do: Calendar.strftime(date, "%-d %B %Y")
end
