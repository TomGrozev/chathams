defmodule ChathamsWeb.Admin.PaymentClaimsLive do
  @moduledoc """
  The payment claims admin page.

  A staff member creates a claim in the portal; an admin confirms or rejects it
  here. Confirming goes through `Chathams.Claims`, which creates the linked
  bank transfer payment in the ledger and writes the audit entry. A claim is
  never edited: the page offers no edit or new form.
  """

  alias Chathams.Claims
  alias Chathams.Claims.PaymentClaim

  use Blank.AdminPage,
    schema: PaymentClaim,
    name: "payment claim",
    plural_name: "payment claims",
    icon: "hero-inbox-arrow-down",
    index_fields: [:inserted_at, :staff_sid, :amount, :paid_on, :status],
    show_fields: [
      :inserted_at,
      :staff_sid,
      :amount,
      :paid_on,
      :note,
      :status,
      :rejection_reason,
      :updated_at
    ],
    edit_fields: [],
    index_buttons: [new: nil]

  defoverridable render: 1, handle_event: 3

  @impl Phoenix.LiveView
  def render(%{live_action: :show} = assigns) do
    claim = assigns.item

    assigns =
      assign(assigns,
        pending?: claim.status == "pending",
        reject_form: to_form(%{}, as: :claim)
      )
      |> assign_new(:confirm_form, fn ->
        to_form(
          %{
            "amount" => Decimal.to_string(claim.amount),
            "received_on" => Date.to_iso8601(claim.paid_on)
          },
          as: :claim
        )
      end)

    ~H"""
    {Blank.AdminPage.admin_show(assigns)}

    <section :if={@pending?} id="claim-decision" class="mt-8 flex flex-col gap-6">
      <.header>
        Decide this claim
        <:subtitle>
          Confirming creates the bank transfer payment. Correct the amount and date to match the
          bank statement if they differ.
        </:subtitle>
      </.header>

      <.simple_form for={@confirm_form} as={:claim} id="claim-confirm-form" phx-submit="confirm">
        <.input field={@confirm_form[:amount]} type="text" label="Confirmed amount" />
        <.input field={@confirm_form[:received_on]} type="date" label="Date received" />
        <:actions>
          <.button variant="primary">Confirm claim</.button>
        </:actions>
      </.simple_form>

      <.simple_form for={@reject_form} as={:claim} id="claim-reject-form" phx-submit="reject">
        <.input
          field={@reject_form[:rejection_reason]}
          type="textarea"
          label="Reason for rejection"
          rows="2"
        />
        <:actions>
          <.button>Reject claim</.button>
        </:actions>
      </.simple_form>
    </section>
    """
  end

  def render(%{live_action: action} = assigns) when action in [:new, :edit] do
    ~H"""
    <section id="claim-not-editable" class="flex flex-col gap-4">
      <.header>
        Payment claims cannot be edited
        <:subtitle>
          A claim keeps what the staff member claimed. Confirm or reject it instead; staff create
          claims in their portal.
        </:subtitle>
      </.header>

      <.link patch={@active_link.url} class="link">Back to payment claims</.link>
    </section>
    """
  end

  def render(assigns), do: Blank.AdminPage.render(assigns)

  @impl Phoenix.LiveView
  def handle_event("confirm", %{"claim" => params}, socket) do
    case Claims.confirm_claim(socket.assigns.item, params,
           audit_context: socket.assigns.audit_context
         ) do
      {:ok, claim} ->
        {:noreply,
         socket
         |> assign(:item, claim)
         |> put_flash(:info, "Payment claim confirmed and payment recorded.")}

      {:error, :not_pending} ->
        {:noreply, put_flash(socket, :error, "This claim has already been decided.")}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "That claim was not found.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:confirm_form, to_form(params, as: :claim))
         |> put_flash(:error, changeset_message(changeset))}
    end
  end

  def handle_event("reject", %{"claim" => params}, socket) do
    case Claims.reject_claim(socket.assigns.item, params["rejection_reason"],
           audit_context: socket.assigns.audit_context
         ) do
      {:ok, claim} ->
        {:noreply,
         socket
         |> assign(:item, claim)
         |> put_flash(:info, "Payment claim rejected.")}

      {:error, :not_pending} ->
        {:noreply, put_flash(socket, :error, "This claim has already been decided.")}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "That claim was not found.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:reject_form, to_form(params, as: :claim))
         |> put_flash(:error, changeset_message(changeset))}
    end
  end

  def handle_event("save", _params, socket) do
    {:noreply, put_flash(socket, :error, "Payment claims cannot be changed.")}
  end

  def handle_event("delete", _params, socket) do
    {:noreply, put_flash(socket, :error, "Payment claims cannot be deleted.")}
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
