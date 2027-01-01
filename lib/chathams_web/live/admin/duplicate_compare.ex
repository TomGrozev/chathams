defmodule ChathamsWeb.Admin.DuplicateCompare do
  @moduledoc """
  The side-by-side compare view for a duplicate page flag.

  The button and the overlay sit together so the review screen can render this
  component as the whole duplicate flag card. The overlay shows the page and
  the earlier page it matches as miniature sheets. Every filled box of the
  earlier page is marked on both sheets:

    * a check when the same sid, box and amount is on both pages,
    * a cross when the box position holds a different amount,
    * a dash when the earlier box is not on this page at all.

  The marks compare read amounts while a scan is in review. When an admin has
  changed a box since, its cell strikes out the read amount and adds the one
  that will count.

  Escape, the Close button, or the backdrop closes the overlay. The two
  decision buttons call `Chathams.Ledger.decide_duplicate/4` with the parent's
  `audit_context`, so an exclusion records the acting admin. After a decision
  the component sends `{:duplicate_decided, flag}` to the LiveView that renders
  it, so the review screen can reload its flags and the page.
  """

  use ChathamsWeb, :live_component

  alias Chathams.Ledger
  alias Chathams.Scans.Page
  alias Chathams.Sheet.Template

  @price_box_count length(Template.price_boxes(1))
  @cash_box_count Template.cash_paid_box_count()

  # The review toolbar's Compare pages link opens the view through
  # `send_update/2`, which passes only these assigns.
  @impl Phoenix.LiveComponent
  def update(%{action: :open}, socket), do: {:ok, assign(socket, open: true, error: nil)}

  def update(assigns, socket) do
    comparison = Ledger.duplicate_comparison(assigns.duplicate)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:comparison, comparison)
     |> assign_new(:open, fn -> false end)
     |> assign_new(:error, fn -> nil end)}
  end

  @impl Phoenix.LiveComponent
  def handle_event("open", _params, socket) do
    {:noreply, assign(socket, open: true, error: nil)}
  end

  def handle_event("close", _params, socket) do
    {:noreply, assign(socket, :open, false)}
  end

  def handle_event("decide", %{"decision" => decision}, socket)
      when decision in ["keep", "exclude"] do
    decision = if decision == "keep", do: :keep, else: :exclude

    case Ledger.decide_duplicate(
           socket.assigns.scan,
           socket.assigns.duplicate,
           decision,
           audit_context: socket.assigns.audit_context
         ) do
      {:ok, flag} ->
        send(self(), {:duplicate_decided, flag})

        {:noreply,
         socket
         |> assign(open: false, error: nil, duplicate: flag)
         |> assign(:comparison, Ledger.duplicate_comparison(flag))}

      {:error, _reason} ->
        {:noreply, assign(socket, :error, "The page could not be updated. Reload and try again.")}
    end
  end

  @impl Phoenix.LiveComponent
  def render(assigns) do
    ~H"""
    <div id={"duplicate-compare-#{@duplicate.id}"}>
      <button
        type="button"
        id={"duplicate-compare-open-#{@duplicate.id}"}
        phx-click="open"
        phx-target={@myself}
        class="rounded-md border border-slate-300 bg-white px-3 py-1.5 text-sm font-medium text-slate-700 shadow-sm hover:bg-slate-50"
      >
        Compare pages
      </button>

      <div
        :if={@open}
        id={"duplicate-compare-overlay-#{@duplicate.id}"}
        phx-window-keydown="close"
        phx-key="Escape"
        phx-target={@myself}
        class="fixed inset-0 z-50 flex items-start justify-center overflow-y-auto p-4 sm:p-8"
        role="dialog"
        aria-modal="true"
        aria-labelledby={"duplicate-compare-title-#{@duplicate.id}"}
      >
        <div
          class="absolute inset-0 bg-slate-900/45"
          phx-click="close"
          phx-target={@myself}
          aria-hidden="true"
        >
        </div>

        <div class="relative w-full max-w-5xl rounded-xl bg-white p-5 shadow-2xl sm:p-6">
          <div class="flex flex-wrap items-baseline gap-x-4 gap-y-2">
            <h2
              id={"duplicate-compare-title-#{@duplicate.id}"}
              class="text-lg font-semibold text-slate-900"
            >
              Page {@comparison.page.number} and page {@comparison.matching_page.number} side by side
            </h2>
            <p class="text-sm text-slate-500">
              Fingerprint match {@comparison.match_share} percent, {@comparison.matched} of {@comparison.sample_count} sample boxes the same.
            </p>
            <button
              type="button"
              id={"duplicate-compare-close-#{@duplicate.id}"}
              phx-click="close"
              phx-target={@myself}
              class="ml-auto rounded-md px-3 py-1.5 text-sm font-medium text-slate-600 hover:bg-slate-100"
            >
              Close
            </button>
          </div>

          <div class="mt-5 grid gap-5 lg:grid-cols-2">
            <.page_mini
              id={"duplicate-compare-earlier-page-#{@duplicate.id}"}
              title={"Page #{@comparison.matching_page.number}"}
              page={@comparison.matching_page}
              marks={@comparison.earlier_marks}
              amounts={@comparison.earlier_amounts}
              changed={@comparison.earlier_changed}
            />
            <.page_mini
              id={"duplicate-compare-this-page-#{@duplicate.id}"}
              title={"Page #{@comparison.page.number}"}
              page={@comparison.page}
              marks={@comparison.current_marks}
              amounts={@comparison.current_amounts}
              changed={@comparison.current_changed}
            />
          </div>

          <div class="mt-3 flex flex-wrap gap-5 text-xs text-slate-500">
            <span class="flex items-center gap-1.5">
              <span class="inline-block size-2.5 rounded-full bg-emerald-500"></span>
              Match: the same box on both pages
            </span>
            <span class="flex items-center gap-1.5">
              <span class="inline-block size-2.5 rounded-full bg-rose-500"></span>
              Differs: the box holds another amount here
            </span>
            <span class="flex items-center gap-1.5">
              <span class="inline-block size-2.5 rounded-full bg-amber-500"></span>
              Missing: the earlier box is not on this page
            </span>
            <span
              :if={@comparison.earlier_changed != %{} or @comparison.current_changed != %{}}
              id={"duplicate-compare-changed-#{@duplicate.id}"}
            >
              Changed in review: the mark compares the struck-out amount, and the other one counts
            </span>
          </div>

          <div :if={is_nil(@duplicate.decision)} class="mt-5 flex flex-wrap items-center gap-3">
            <button
              type="button"
              id={"duplicate-compare-exclude-#{@duplicate.id}"}
              phx-click="decide"
              phx-value-decision="exclude"
              phx-target={@myself}
              class="rounded-md bg-rose-600 px-3 py-1.5 text-sm font-semibold text-white shadow-sm hover:bg-rose-700"
            >
              Exclude page {@comparison.page.number}
            </button>
            <button
              type="button"
              id={"duplicate-compare-keep-#{@duplicate.id}"}
              phx-click="decide"
              phx-value-decision="keep"
              phx-target={@myself}
              class="rounded-md border border-slate-300 bg-white px-3 py-1.5 text-sm font-medium text-slate-700 shadow-sm hover:bg-slate-50"
            >
              Keep page {@comparison.page.number}
            </button>
            <span class="text-sm text-slate-500">
              Keep only if this is different paper. Kept, its amounts post a second time.
            </span>
          </div>

          <p
            :if={@error}
            id={"duplicate-compare-error-#{@duplicate.id}"}
            class="mt-3 text-sm text-rose-600"
          >
            {@error}
          </p>
        </div>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :page, Page, required: true
  attr :marks, :map, required: true
  attr :amounts, :map, required: true, doc: "the amounts the marks compare, by box"
  attr :changed, :map, required: true, doc: "the amounts that count instead, by box"

  defp page_mini(assigns) do
    assigns =
      assigns
      |> assign(:rows, mini_rows(assigns))
      |> assign(:price_box_count, @price_box_count)
      |> assign(:cash_box_count, @cash_box_count)

    ~H"""
    <section id={@id}>
      <h3 class="mb-1.5 flex items-baseline gap-2 text-sm font-semibold text-slate-800">
        {@title}
        <span :if={@page.excluded_at} class="text-xs font-normal text-rose-600">(excluded)</span>
      </h3>
      <div class="rounded-md border border-slate-200 bg-white p-2">
        <div
          :for={row <- @rows}
          class="mb-1 grid items-stretch gap-1 last:mb-0"
          style={"grid-template-columns: 44px repeat(#{@price_box_count}, minmax(0, 1fr)) 3px repeat(#{@cash_box_count}, minmax(0, 1fr))"}
        >
          <span class="truncate font-mono text-[9px] leading-5 text-slate-500" title={row.sid}>
            {row.sid}
          </span>
          <.mini_box :for={cell <- row.price} cell={cell} />
          <span class="w-px bg-slate-200"></span>
          <.mini_box :for={cell <- row.cash} cell={cell} />
        </div>
      </div>
    </section>
    """
  end

  attr :cell, :map, required: true

  defp mini_box(assigns) do
    ~H"""
    <span class={cell_class(@cell.mark)} data-mark={@cell.mark} title={@cell.title}>
      <%= if @cell.changed? do %>
        <del :if={@cell.amount} class="font-normal">{@cell.amount}</del>
        <ins class="no-underline">{@cell.counts || "–"}</ins>
      <% else %>
        {@cell.amount}
      <% end %>
    </span>
    """
  end

  defp mini_rows(%{page: page} = assigns) do
    page.read
    |> Map.get("rows", [])
    |> Enum.map(fn row ->
      number = row["number"]

      %{
        sid: row["sid"] || "",
        price: for(n <- 1..@price_box_count, do: mini_cell(assigns, {number, :price_box, n})),
        cash: for(n <- 1..@cash_box_count, do: mini_cell(assigns, {number, :cash_paid_box, n}))
      }
    end)
  end

  defp mini_cell(%{marks: marks, amounts: amounts, changed: changed}, box_key) do
    mark = marks[box_key]

    %{
      amount: amounts[box_key],
      changed?: Map.has_key?(changed, box_key),
      counts: changed[box_key],
      mark: mark,
      title: cell_title(mark)
    }
  end

  defp cell_title(:match), do: "Same box and amount on both pages"
  defp cell_title(:differs), do: "Same box, different amount on this page"
  defp cell_title(:missing), do: "Not on this page"
  defp cell_title(nil), do: nil

  defp cell_class(mark) do
    [
      "flex min-h-5 flex-col items-center justify-center overflow-hidden rounded-[2px] border text-[9px] leading-none tabular-nums",
      mark_class(mark)
    ]
  end

  defp mark_class(:match), do: "border-emerald-500 bg-emerald-50 font-semibold text-emerald-900"
  defp mark_class(:differs), do: "border-rose-500 bg-rose-50 font-semibold text-rose-900"
  defp mark_class(:missing), do: "border-amber-500 bg-amber-50 font-semibold text-amber-900"
  defp mark_class(nil), do: "border-slate-300 bg-white text-slate-700"
end
