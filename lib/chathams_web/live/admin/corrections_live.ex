defmodule ChathamsWeb.Admin.CorrectionsLive do
  @moduledoc """
  Corrections on a posted scan.

  A posted scan is read-only except here: an admin can correct one price box
  amount with a required reason, or exclude a page with a reason so it stops
  counting. Every action goes through `Chathams.Ledger`, which writes the
  audit entry with the admin.
  """

  use Blank.Web, :live_view
  use Blank.Authorization, :scan

  alias Chathams.Ledger
  alias Chathams.Money
  alias Chathams.Scans
  alias Chathams.Scans.Scan

  @reasons %{
    "duplicate" => :duplicate,
    "blank_page" => :blank_page,
    "unreadable" => :unreadable,
    "other" => :other
  }

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       scan: nil,
       purchases: [],
       payments: [],
       pages: [],
       error: nil,
       notice: nil
     )
     |> attach_hook(:corrections_active_link, :handle_params, fn _params, _uri, socket ->
       {:cont, assign(socket, :active_link, %{key: :scans})}
     end)}
  end

  @impl Phoenix.LiveView
  def handle_params(%{"id" => id}, _url, socket) do
    case Integer.parse(id) do
      {scan_id, ""} -> open_scan(socket, scan_id)
      _ -> back_to_scans(socket)
    end
  end

  defp open_scan(socket, scan_id) do
    case Scans.get_scan(scan_id) do
      %Scan{} = scan ->
        if Ledger.posted?(scan) do
          {:noreply, load(socket, scan)}
        else
          back_to_scans(socket)
        end

      _other ->
        back_to_scans(socket)
    end
  end

  defp back_to_scans(socket) do
    {:noreply, push_navigate(socket, to: Path.join(socket.assigns.path_prefix, "/scans"))}
  end

  @impl Phoenix.LiveView
  def handle_event("correct", params, socket) do
    purchase = find_purchase(socket.assigns.purchases, params["purchase_id"])

    if purchase do
      correct(socket, purchase, params)
    else
      {:noreply, assign(socket, :error, "That price box was not found on this scan.")}
    end
  end

  def handle_event("correct_payment", params, socket) do
    payment = find_payment(socket.assigns.payments, params["payment_id"])

    if payment do
      correct_payment(socket, payment, params)
    else
      {:noreply, assign(socket, :error, "That payment was not found on this scan.")}
    end
  end

  def handle_event("exclude", params, socket) do
    page = find_page(socket.assigns.pages, params["page_id"])
    reason = Map.get(@reasons, params["reason"])

    if page && reason do
      case Ledger.exclude_page(socket.assigns.scan, page, reason,
             note: params["note"],
             audit_context: socket.assigns.audit_context
           ) do
        {:ok, _page} ->
          {:noreply,
           socket
           |> load()
           |> assign(:error, nil)
           |> put_flash(:info, "Page excluded.")}

        {:error, :note_required} ->
          {:noreply, assign(socket, :error, "A note is required for any other reason.")}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, assign(socket, :error, changeset_message(changeset))}
      end
    else
      {:noreply, assign(socket, :error, "Choose a page and a reason.")}
    end
  end

  def handle_event("include", params, socket) do
    page = find_page(socket.assigns.pages, params["page_id"])

    if page do
      case Ledger.include_page(socket.assigns.scan, page,
             audit_context: socket.assigns.audit_context
           ) do
        {:ok, _page} ->
          {:noreply,
           socket
           |> load()
           |> assign(:error, nil)
           |> put_flash(:info, "Page included again.")}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, assign(socket, :error, changeset_message(changeset))}

        {:error, {:blocked, blockers}} ->
          {:noreply, assign(socket, :error, inclusion_error(blockers))}

        {:error, _reason} ->
          {:noreply, assign(socket, :error, "That page was not found on this scan.")}
      end
    else
      {:noreply, assign(socket, :error, "That page was not found on this scan.")}
    end
  end

  # A page excluded before Post was never gated, and after Post nothing on it
  # can be repaired. Name what the admin must fix before it can come back.
  defp inclusion_error(blockers) do
    reasons = blockers |> Enum.map(&inclusion_blocker/1) |> Enum.uniq()
    "This page cannot come back yet. " <> Enum.join(reasons, " ")
  end

  defp inclusion_blocker({:row_without_staff, row}),
    do: "Row #{row.number} has no staff member."

  defp inclusion_blocker({:undecided_duplicate, _duplicate}),
    do: "This page is an undecided duplicate."

  defp inclusion_blocker({:open_flag, %{kind: :page_flag}}),
    do: "The corner markers were not found, so nothing on this page was read."

  defp inclusion_blocker({:open_flag, %{kind: :handwritten_sid, row: row}}),
    do: "Row #{row.number} has no staff member."

  defp inclusion_blocker({:open_flag, _flag}),
    do: "A box on this page is not reviewed."

  defp correct(socket, purchase, params) do
    case Ledger.correct_purchase(
           socket.assigns.scan,
           purchase,
           params["amount"],
           params["reason"],
           audit_context: socket.assigns.audit_context
         ) do
      {:ok, corrected} ->
        {:noreply,
         socket
         |> load()
         |> assign(:error, nil)
         |> put_flash(:info, "Amount corrected to #{Money.format(corrected.amount)}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :error, changeset_message(changeset))}

      {:error, :not_posted} ->
        {:noreply, assign(socket, :error, "Only a posted scan can be corrected.")}

      {:error, :not_found} ->
        {:noreply, assign(socket, :error, "That price box was not found on this scan.")}
    end
  end

  defp correct_payment(socket, payment, params) do
    case Ledger.correct_payment(
           socket.assigns.scan,
           payment,
           params["amount"],
           params["reason"],
           audit_context: socket.assigns.audit_context
         ) do
      {:ok, corrected} ->
        {:noreply,
         socket
         |> load()
         |> assign(:error, nil)
         |> put_flash(:info, "Payment corrected to #{Money.format(corrected.amount)}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :error, changeset_message(changeset))}

      {:error, :not_posted} ->
        {:noreply, assign(socket, :error, "Only a posted scan can be corrected.")}

      {:error, :not_found} ->
        {:noreply, assign(socket, :error, "That payment was not found on this scan.")}
    end
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <.header>
      Correct a posted scan
      <:subtitle>
        Correct a price box or cash payment amount, or exclude a page. Every change keeps the reason and the admin.
      </:subtitle>
      <:actions>
        <.button navigate={Path.join(@path_prefix, "/scans/#{@scan.id}")}>Back to scan</.button>
      </:actions>
    </.header>

    <p :if={@error} id="correction-error" class="mt-4 rounded-lg bg-error/10 p-3 text-sm text-error">
      {@error}
    </p>

    <section id="posted-purchases" class="mt-8">
      <h2 class="text-lg font-semibold">Price boxes</h2>

      <div
        :for={purchase <- @purchases}
        id={"purchase-#{purchase.id}"}
        class="mt-3 rounded-xl bg-base-200 p-4"
      >
        <p class="text-sm">
          Page {purchase.row.page.number}, row {purchase.row.number}, box {purchase.number}:
          <span class="font-semibold">{amount_text(purchase.amount)}</span>
          <span :if={purchase.review_state == "empty"}> (marked empty)</span>
        </p>

        <form
          :if={purchase.review_state != "empty"}
          id={"correct-purchase-#{purchase.id}"}
          phx-submit="correct"
          class="mt-3 flex flex-wrap items-end gap-3"
        >
          <input type="hidden" name="purchase_id" value={purchase.id} />
          <label for={"amount-#{purchase.id}"} class="flex flex-col gap-1 text-sm">
            Amount
            <input
              id={"amount-#{purchase.id}"}
              name="amount"
              type="text"
              value={purchase.amount}
              class="input input-bordered input-sm"
            />
          </label>
          <label for={"reason-#{purchase.id}"} class="flex flex-col gap-1 text-sm">
            Reason
            <input
              id={"reason-#{purchase.id}"}
              name="reason"
              type="text"
              class="input input-bordered input-sm"
            />
          </label>
          <.button id={"correct-button-#{purchase.id}"} type="submit" class="btn-sm">
            Correct amount
          </.button>
        </form>
      </div>
    </section>

    <section id="posted-payments" class="mt-8">
      <h2 class="text-lg font-semibold">Cash payments</h2>
      <p :if={@payments == []} class="mt-2 text-sm">No cash payments came from this scan.</p>

      <div
        :for={payment <- @payments}
        id={"payment-#{payment.id}"}
        class="mt-3 rounded-xl bg-base-200 p-4"
      >
        <p class="text-sm">
          Page {payment.row.page.number}, row {payment.row.number}: cash paid
          <span class="font-semibold">{Money.format(payment.amount)}</span>
          for {payment.staff.full_name || payment.staff_sid}
        </p>

        <form
          id={"correct-payment-#{payment.id}"}
          phx-submit="correct_payment"
          class="mt-3 flex flex-wrap items-end gap-3"
        >
          <input type="hidden" name="payment_id" value={payment.id} />
          <label for={"payment-amount-#{payment.id}"} class="flex flex-col gap-1 text-sm">
            Amount
            <input
              id={"payment-amount-#{payment.id}"}
              name="amount"
              type="text"
              value={payment.amount}
              class="input input-bordered input-sm"
            />
          </label>
          <label for={"payment-reason-#{payment.id}"} class="flex flex-col gap-1 text-sm">
            Reason
            <input
              id={"payment-reason-#{payment.id}"}
              name="reason"
              type="text"
              class="input input-bordered input-sm"
            />
          </label>
          <.button id={"correct-payment-button-#{payment.id}"} type="submit" class="btn-sm">
            Correct amount
          </.button>
        </form>
      </div>
    </section>

    <section id="posted-pages" class="mt-8">
      <h2 class="text-lg font-semibold">Pages</h2>

      <div :for={page <- @pages} id={"page-#{page.id}"} class="mt-3 rounded-xl bg-base-200 p-4">
        <p class="text-sm">
          Page {page.number}
          <span :if={page.excluded_at} class="text-error">
            excluded ({page.exclusion_reason})
          </span>
        </p>

        <button
          :if={page.excluded_at}
          id={"include-page-#{page.id}"}
          phx-click="include"
          phx-value-page_id={page.id}
          class="btn btn-sm mt-2"
        >
          Include page
        </button>
      </div>

      <form id="exclude-page-form" phx-submit="exclude" class="mt-6 flex flex-wrap items-end gap-3">
        <label for="exclude-page" class="flex flex-col gap-1 text-sm">
          Page
          <select id="exclude-page" name="page_id" class="select select-bordered select-sm">
            <option :for={page <- @pages} value={page.id} disabled={not is_nil(page.excluded_at)}>
              Page {page.number}
            </option>
          </select>
        </label>
        <label for="exclude-reason" class="flex flex-col gap-1 text-sm">
          Reason
          <select id="exclude-reason" name="reason" class="select select-bordered select-sm">
            <option value="duplicate">Duplicate</option>
            <option value="blank_page">Blank page</option>
            <option value="unreadable">Unreadable</option>
            <option value="other">Other</option>
          </select>
        </label>
        <label for="exclude-note" class="flex flex-col gap-1 text-sm">
          Note (required for Other)
          <input id="exclude-note" name="note" type="text" class="input input-bordered input-sm" />
        </label>
        <.button id="exclude-page-button" type="submit" class="btn-sm">Exclude page</.button>
      </form>
    </section>
    """
  end

  defp load(socket, scan) do
    scan = Scans.get_scan_with_pages!(scan.id)

    assign(socket,
      scan: scan,
      purchases: Ledger.list_purchases(scan),
      payments: Ledger.payments_for_scan(scan),
      pages: scan.pages
    )
  end

  defp load(socket), do: load(socket, socket.assigns.scan)

  defp find_purchase(purchases, id) do
    Enum.find(purchases, &(Integer.to_string(&1.id) == id))
  end

  defp find_payment(payments, id) do
    Enum.find(payments, &(Integer.to_string(&1.id) == id))
  end

  defp find_page(pages, id) do
    Enum.find(pages, &(Integer.to_string(&1.id) == id))
  end

  defp amount_text(nil), do: "no amount"
  defp amount_text(amount), do: Money.format(amount)

  defp changeset_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join(", ", fn {field, messages} ->
      "#{Phoenix.Naming.humanize(field)} #{Enum.join(messages, ", ")}"
    end)
  end
end
