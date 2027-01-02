defmodule ChathamsWeb.Admin.HomeLive do
  @moduledoc """
  The admin landing page: what needs work, each number linked to its page.

  Blank's own dashboard sits at `/admin`; a mount hook sends it here so this
  is the admin landing page.
  """

  use Blank.Web, :live_view
  use Blank.Authorization, :home

  alias Chathams.Money
  alias Chathams.Reports

  on_mount {__MODULE__, :active_link}

  @doc false
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont, Phoenix.LiveView.Socket.t()}
  def on_mount(:active_link, _params, _session, socket) do
    {:cont,
     attach_hook(socket, :home_active_link, :handle_params, fn _params, _uri, socket ->
       {:cont, assign(socket, :active_link, %{key: :home})}
     end)}
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <.header>
        Chathams
        <:actions>
          <.button id="home-print-sheets" navigate={Path.join(@path_prefix, "/sheets/print")}>
            <.icon name="hero-printer" class="h-5 w-5 mr-2" /> Print ledger sheets
          </.button>
        </:actions>
      </.header>

      <div class="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
        <.home_card
          id="total-owed"
          label="Total owed"
          value={Money.format(@summary.total_owed)}
          href={report_path(@path_prefix, "balances")}
          note="Spend on accounts, credits not counted"
        />
        <.home_card
          id="above-limit"
          label="Staff above the limit"
          value={Integer.to_string(@summary.above_limit)}
          href={report_path(@path_prefix, "balances")}
          note="Active staff only"
        />
        <.home_card
          id="scans-in-review"
          label="Scans in review"
          value={Integer.to_string(@summary.scans_in_review)}
          href={Path.join(@path_prefix, "/scans")}
          note="Waiting for an admin to post"
        />
        <.home_card
          id="pending-claims"
          label="Pending claims"
          value={Integer.to_string(@summary.pending_claims)}
          href={Path.join(@path_prefix, "/payment-claims")}
          note="Bank transfers staff say they paid"
        />
      </div>

      <section id="reports" class="space-y-2">
        <h2 class="text-lg font-semibold">Reports</h2>
        <nav class="flex flex-wrap gap-2" aria-label="Reports">
          <.link
            :for={{report, label} <- Reports.reports()}
            id={"home-report-#{report}"}
            navigate={report_path(@path_prefix, report)}
            class="btn btn-sm"
          >
            {label}
          </.link>
        </nav>
      </section>
    </div>
    """
  end

  attr :id, :string, required: true, doc: "Element id, also the link target id."
  attr :label, :string, required: true, doc: "What the number counts."
  attr :value, :string, required: true, doc: "The formatted number."
  attr :href, :string, required: true, doc: "The page the card links to."
  attr :note, :string, required: true, doc: "One line under the number."
  attr :rest, :global

  defp home_card(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@href}
      class="block rounded-lg bg-base-200 p-5 ring-1 ring-inset ring-base-300 transition hover:bg-base-300"
      {@rest}
    >
      <span class="block text-sm text-base-content/60">{@label}</span>
      <strong class="mt-1 block text-3xl tracking-tight">{@value}</strong>
      <span class="mt-2 block text-xs text-base-content/50">{@note}</span>
    </.link>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :summary, Reports.home())}
  end

  defp report_path(prefix, report), do: Path.join(prefix, "/reports/#{report}")
end
