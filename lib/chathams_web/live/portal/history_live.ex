defmodule ChathamsWeb.Portal.HistoryLive do
  @moduledoc """
  The signed-in staff member's history by collection. Each collection reads
  top to bottom: its purchases with the price box as they wrote it, the cash
  and transfers they paid, any adjustment, then the sum from the balance
  brought forward to the balance after it.

  The page reads only the signed-in staff member's records. No parameter
  chooses whose history it shows.
  """
  use ChathamsWeb, :live_view

  import ChathamsWeb.PortalComponents

  alias Chathams.Ledger
  alias Chathams.Ledger.{Adjustment, Payment, Purchase}
  alias Chathams.Scans

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current={:history} reminder={@reminder}>
      <section class="pt-page-head pt-rise">
        <h1 class="pt-title">Your history</h1>
        <p class="pt-lede">
          Each collection shows what you bought, what you paid, and your balance after it.
        </p>
      </section>

      <p :if={@history == []} id="no-history" class="pt-empty pt-rise">
        Nothing yet. Your purchases show here once an admin posts the scan.
      </p>

      <section
        :for={{entry, brought_forward} <- @history}
        id={section_id(entry)}
        class="pt-card pt-collection pt-rise"
        aria-labelledby={"#{section_id(entry)}-title"}
      >
        <header class="pt-collection-head">
          <h2 id={"#{section_id(entry)}-title"} class="pt-section-title">{heading(entry)}</h2>
          <p class="pt-small">{counts(entry)}</p>
        </header>

        <div :if={entry.purchases != []} class="pt-block">
          <h3 class="pt-block-title">Bought</h3>
          <ul class="pt-lines">
            <li :for={purchase <- entry.purchases} id={"purchase-#{purchase.id}"} class="pt-line">
              <.box_crop src={@crops[purchase.id]} />
              <span class="pt-what">Box {purchase.number}</span>
              <span class="pt-amount">{money(purchase.amount)}</span>
            </li>
          </ul>
        </div>

        <div :if={entry.payments != []} class="pt-block">
          <h3 class="pt-block-title">Paid</h3>
          <ul class="pt-lines">
            <li
              :for={payment <- entry.payments}
              id={"payment-#{payment.id}"}
              class="pt-line is-payment"
            >
              <span class="pt-what">{payment_label(payment)}</span>
              <span class="pt-amount">
                <span class="pt-op" aria-hidden="true">−</span>{money(payment.amount)}
              </span>
            </li>
          </ul>
        </div>

        <div :if={entry.adjustments != []} class="pt-block">
          <h3 class="pt-block-title">Adjusted</h3>
          <ul class="pt-lines">
            <li
              :for={adjustment <- entry.adjustments}
              id={"adjustment-#{adjustment.id}"}
              class="pt-line"
            >
              <span class="pt-what">{adjustment_label(adjustment)}</span>
              <span class="pt-amount">{adjustment_amount(adjustment)}</span>
            </li>
          </ul>
        </div>

        <.collection_sum entry={entry} brought_forward={brought_forward} />
      </section>
    </Layouts.app>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    history = Ledger.staff_history(socket.assigns.current_staff)

    {:ok,
     assign(socket,
       page_title: "Your history",
       history: with_brought_forward(history),
       crops: crops(history)
     )}
  end

  # ponytail: one storage read per purchase on every mount, inlined as data
  # URIs like the review screen. Fine for a person's few hundred boxes a year;
  # the upgrade is an owner-checked crop route the browser can cache.
  defp crops(history) do
    for entry <- history, %Purchase{} = purchase <- entry.purchases, into: %{} do
      {purchase.id, crop_src(purchase)}
    end
  end

  defp crop_src(%Purchase{row: %{page: page} = row} = purchase) do
    case Scans.price_box_crop(page.scan, page.number, row.number, purchase.number) do
      {:ok, png} -> "data:image/png;base64," <> Base.encode64(png)
      {:error, _reason} -> nil
    end
  end

  defp section_id(%{collected_on: nil}), do: "collection-open"
  defp section_id(%{collected_on: date}), do: "collection-#{Date.to_iso8601(date)}"

  defp heading(%{collected_on: nil}), do: "Since the last collection"
  defp heading(%{collected_on: date}), do: Calendar.strftime(date, "%-d %B %Y")

  defp counts(entry) do
    [
      entry.purchases != [] && purchase_count(entry.purchases),
      entry.payments != [] && count(entry.payments, "payment"),
      entry.adjustments != [] && count(entry.adjustments, "adjustment")
    ]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
  end

  defp count([_one], noun), do: "1 #{noun}"
  defp count(records, noun), do: "#{length(records)} #{noun}s"

  defp payment_label(%Payment{method: "cash", row_id: row_id} = payment) when not is_nil(row_id),
    do: "Cash on the sheet, " <> date(payment.received_on)

  defp payment_label(%Payment{method: "cash"} = payment),
    do: "Cash, " <> date(payment.received_on)

  defp payment_label(%Payment{method: "bank_transfer"} = payment),
    do: "Bank transfer, " <> date(payment.received_on)

  defp adjustment_label(%Adjustment{} = adjustment),
    do: "#{adjustment.reason}, " <> date(adjustment.entry_date)

  defp adjustment_amount(%Adjustment{amount: amount}) do
    if Decimal.negative?(amount), do: "Credit " <> money(amount), else: money(amount)
  end

  defp date(date), do: Calendar.strftime(date, "%-d %B")
end
