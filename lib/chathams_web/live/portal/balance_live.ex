defmodule ChathamsWeb.Portal.BalanceLive do
  @moduledoc """
  The portal home: the signed-in staff member's balance and the sum of their
  latest collection.
  """
  use ChathamsWeb, :live_view

  import ChathamsWeb.PortalComponents

  alias Chathams.Ledger

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current={:balance} reminder={@reminder}>
      <p class="pt-greeting pt-rise">Hello {@current_staff.first_name}.</p>

      <section id="balance-summary" class="pt-hero pt-rise" aria-labelledby="balance-label">
        <h1 id="balance-label" class="pt-hero-label">{balance_label(@balance)}</h1>
        <.display_amount id="balance" amount={@balance} class={credit?(@balance) && "is-credit"} />
        <p :if={credit?(@balance)} class="pt-small">Your next purchases come off this credit.</p>
      </section>

      <section
        :if={@latest}
        id="latest-collection"
        class="pt-rise"
        aria-labelledby="latest-collection-title"
      >
        <div class="pt-section-head">
          <h2 id="latest-collection-title" class="pt-section-title">Latest collection</h2>
          <.link navigate={~p"/history"} class="pt-link">See your history</.link>
        </div>
        <div class="pt-card pt-receipt">
          <div class="pt-receipt-head">
            <span class="pt-receipt-date">{date(@latest.collected_on)}</span>
            <span class="pt-small">{purchase_count(@latest.purchases)}</span>
          </div>
          <.collection_sum entry={@latest} brought_forward={@brought_forward} />
        </div>
      </section>

      <p :if={!@latest} id="no-collections" class="pt-empty pt-rise">
        No purchases of yours have been posted yet.
        <.link navigate={~p"/prices"} class="pt-link">See the price list</.link>
      </p>
    </Layouts.app>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    staff = socket.assigns.current_staff

    {latest, brought_forward} =
      staff
      |> Ledger.staff_history()
      |> with_brought_forward()
      |> Enum.find({nil, nil}, fn {entry, _} -> entry.collected_on && entry.purchases != [] end)

    {:ok,
     assign(socket,
       page_title: "Your balance",
       balance: Ledger.balance(staff),
       latest: latest,
       brought_forward: brought_forward
     )}
  end

  defp balance_label(balance) do
    if credit?(balance), do: "Your credit", else: "Your balance"
  end

  defp date(date), do: Calendar.strftime(date, "%-d %B %Y")
end
