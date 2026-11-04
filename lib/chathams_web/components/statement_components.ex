defmodule ChathamsWeb.StatementComponents do
  @moduledoc """
  The staff statement markup, shared by the portal page and the admin view.

  A statement is one staff member's history by collection: purchases,
  payments, adjustments, claims and the running balance, from the oldest
  collection to the balance now.
  """

  use Phoenix.Component

  import ChathamsWeb.PortalComponents,
    only: [balance_text: 1, collection_sum: 1, money: 1, with_brought_forward: 1]

  alias Chathams.Ledger.{Adjustment, Payment}
  alias ChathamsWeb.Money

  @doc """
  Renders a staff statement.
  """
  attr :statement, :map, required: true, doc: "the statement from `Chathams.Reports.statement/1`"
  attr :id_prefix, :string, default: "statement", doc: "prefix for the section ids"
  attr :rest, :global

  @spec statement(map()) :: Phoenix.LiveView.Rendered.t()
  def statement(assigns) do
    assigns = assign(assigns, :entries, with_brought_forward(assigns.statement.entries))

    ~H"""
    <p :if={@entries == []} id={"#{@id_prefix}-empty"} class="pt-empty">
      There is nothing on this statement yet.
    </p>

    <section
      :for={{entry, brought_forward} <- @entries}
      id={"#{@id_prefix}-#{section_suffix(entry)}"}
      class="pt-card pt-collection pt-rise"
      aria-labelledby={"#{@id_prefix}-#{section_suffix(entry)}-title"}
      {@rest}
    >
      <header class="pt-collection-head">
        <h2 id={"#{@id_prefix}-#{section_suffix(entry)}-title"} class="pt-section-title">
          {heading(entry)}
        </h2>
      </header>

      <div :if={entry.purchases != []} class="pt-block">
        <h3 class="pt-block-title">Bought</h3>
        <ul class="pt-lines">
          <li :for={purchase <- entry.purchases} class="pt-line">
            <span class="pt-what">Box {purchase.number}</span>
            <span class="pt-amount">{money(purchase.amount)}</span>
          </li>
        </ul>
      </div>

      <div :if={entry.payments != []} class="pt-block">
        <h3 class="pt-block-title">Paid</h3>
        <ul class="pt-lines">
          <li :for={payment <- entry.payments} class="pt-line is-payment">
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
          <li :for={adjustment <- entry.adjustments} class="pt-line">
            <span class="pt-what">{adjustment_label(adjustment)}</span>
            <span class="pt-amount">{Money.balance(adjustment.amount)}</span>
          </li>
        </ul>
      </div>

      <div :if={entry.claims != []} class="pt-block">
        <h3 class="pt-block-title">Claimed</h3>
        <ul class="pt-lines">
          <li :for={claim <- entry.claims} class="pt-line">
            <span class="pt-what">
              Bank transfer, {date(claim.paid_on)}
              <span class="pt-chip">{status_label(claim.status)}</span>
            </span>
            <span class="pt-amount">{money(claim.amount)}</span>
          </li>
        </ul>
        <p :for={claim <- entry.claims} :if={claim.rejection_reason} class="pt-small">
          {claim.rejection_reason}
        </p>
      </div>

      <div :if={entry.reminders != []} class="pt-block">
        <h3 class="pt-block-title">Reminded</h3>
        <ul class="pt-lines">
          <li :for={reminder <- entry.reminders} class="pt-line">
            <span class="pt-what">
              Reminder, {date(reminder.sent_on)}
              <span class="pt-chip">{level_label(reminder.level)}</span>
            </span>
            <span class="pt-amount">{balance_text(reminder.balance)}</span>
          </li>
        </ul>
      </div>

      <.collection_sum entry={entry} brought_forward={brought_forward} />
    </section>
    """
  end

  defp section_suffix(%{collected_on: nil}), do: "open"
  defp section_suffix(%{collected_on: date}), do: Date.to_iso8601(date)

  defp heading(%{collected_on: nil}), do: "Since the last collection"
  defp heading(%{collected_on: date}), do: Calendar.strftime(date, "%-d %B %Y")

  defp payment_label(%Payment{method: "cash", row_id: row_id} = payment) when not is_nil(row_id),
    do: "Cash on the sheet, " <> date(payment.received_on)

  defp payment_label(%Payment{method: "cash"} = payment),
    do: "Cash, " <> date(payment.received_on)

  defp payment_label(%Payment{method: "bank_transfer"} = payment),
    do: "Bank transfer, " <> date(payment.received_on)

  defp adjustment_label(%Adjustment{} = adjustment),
    do: "#{adjustment.reason}, " <> date(adjustment.entry_date)

  defp status_label("pending"), do: "Pending"
  defp status_label("confirmed"), do: "Confirmed"
  defp status_label("rejected"), do: "Rejected"
  defp status_label("cancelled"), do: "Cancelled"
  defp status_label(other), do: other

  defp level_label(:firm), do: "Firm"
  defp level_label(_level), do: "Normal"

  defp date(nil), do: ""
  defp date(date), do: Calendar.strftime(date, "%-d %B")
end
