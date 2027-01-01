defmodule ChathamsWeb.StatementComponents do
  @moduledoc """
  The staff statement markup, shared by the portal page and the admin view.

  A statement is one staff member's history by collection: purchases,
  payments, adjustments, claims and the running balance, from the oldest
  collection to the balance now.
  """

  use Phoenix.Component

  import ChathamsWeb.PortalComponents,
    only: [
      adjustment_label: 1,
      balance_text: 1,
      collection_heading: 1,
      collection_key: 1,
      collection_sum: 1,
      money: 1,
      payment_label: 1,
      short_date: 1,
      with_brought_forward: 1
    ]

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
      id={"#{@id_prefix}-#{collection_key(entry)}"}
      class="pt-card pt-collection pt-rise"
      aria-labelledby={"#{@id_prefix}-#{collection_key(entry)}-title"}
      {@rest}
    >
      <header class="pt-collection-head">
        <h2 id={"#{@id_prefix}-#{collection_key(entry)}-title"} class="pt-section-title">
          {collection_heading(entry)}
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
            <span class="pt-amount">{balance_text(adjustment.amount)}</span>
          </li>
        </ul>
      </div>

      <div :if={entry.claims != []} class="pt-block">
        <h3 class="pt-block-title">Claimed</h3>
        <ul class="pt-lines">
          <li :for={claim <- entry.claims} class="pt-line">
            <span class="pt-what">
              Bank transfer, {short_date(claim.paid_on)}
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
              Reminder, {Calendar.strftime(
                DateTime.shift_zone!(reminder.sent_at, Chathams.Clock.zone()),
                "%-d %B %Y, %H:%M"
              )}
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

  defp status_label("pending"), do: "Pending"
  defp status_label("confirmed"), do: "Confirmed"
  defp status_label("rejected"), do: "Rejected"
  defp status_label("cancelled"), do: "Cancelled"
  defp status_label(other), do: other

  defp level_label(:firm), do: "Firm"
  defp level_label(_level), do: "Normal"
end
