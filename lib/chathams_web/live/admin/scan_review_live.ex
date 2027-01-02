defmodule ChathamsWeb.Admin.ScanReviewLive do
  @moduledoc """
  The review screen: an admin works through one scan's flags, box after box,
  and then posts the scan. After Post only the open work on an excluded page can
  change, so the admin can settle it and include the page.

  Every box, row and page the admin can open has a reference string (`ref`):
  `p-ID` and `c-ID` for price and cash paid boxes, `e-ROW-KIND-NUMBER` for a
  box read as empty, `r-ID` for a row, `d-ID` for a duplicate page decision and
  `g-ID` for a page without corner markers.
  """

  use Blank.Web, :live_view
  use Blank.Authorization, :scan

  alias Chathams.Clock
  alias Chathams.Ledger
  alias Chathams.Ledger.{CashPaidBoxRead, Flag, Purchase}
  alias Chathams.Money
  alias Chathams.PostingRules
  alias Chathams.Scans
  alias Chathams.Settings
  alias Chathams.Sheet.Template

  import Chathams.PostingRules, only: [is_posted_status: 1, is_posting_review_state: 1]

  on_mount {__MODULE__, :active_link}

  @doc false
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont, Phoenix.LiveView.Socket.t()}
  def on_mount(:active_link, _params, _session, socket) do
    # Blank.Nav only assigns an active link for registered admin pages. This
    # route is a LiveView inside the admin block, so give the layout a keyless
    # link after Blank's own hook runs.
    {:cont,
     attach_hook(socket, :scan_review_active_link, :handle_params, fn _params, _uri, socket ->
       {:cont, assign(socket, :active_link, %{key: :scans})}
     end)}
  end

  # Order matters: the flag bar lists groups worst kind first, as in the
  # prototype, so this is a keyword list rather than a map. `label` names one
  # flag, `title` heads the card, and `short` counts the group in the flag bar.
  @groups [
    low_score_amount: %{
      label: "Low-score amount",
      title: "Low-score amounts",
      short: {"amount", "amounts"}
    },
    cut_split_box: %{
      label: "Cut-split box",
      title: "Cut-split boxes",
      short: {"cut-split", "cut-splits"}
    },
    handwritten_sid: %{
      label: "Handwritten sid",
      title: "Handwritten sids",
      short: {"sid", "sids"}
    },
    duplicate_page: %{
      label: "Duplicate page",
      title: "Duplicate pages",
      short: {"duplicate", "duplicates"}
    },
    page_flag: %{
      label: "Page without markers",
      title: "Pages without markers",
      short: {"unread page", "unread pages"}
    }
  ]

  @impl Phoenix.LiveView
  def mount(%{"id" => id} = params, _session, socket) do
    scan = Scans.get_scan_for_review!(scan_id(id))
    :ok = Ledger.ensure_ingested(scan)
    settings = Settings.get()

    socket =
      socket
      |> assign(scan: scan, page_title: "Review #{scan.original_file_name}")
      |> assign(
        sheet: %{
          shop: settings.sheet_footer_line_1,
          purchases: settings.sheet_purchases_heading,
          cash_paid: settings.sheet_cash_paid_heading
        }
      )
      |> assign(will_post_open: true, post_confirm: false, blockers: [], exclude: nil)
      |> assign(
        owner_query: "",
        owners: [],
        owners_replaced?: false,
        directory_unavailable?: false,
        amount_error: nil,
        row_error: nil
      )
      |> load()

    {:ok, open_first(socket, params["page"])}
  end

  # A posted scan opens on a flag only when a link names the page, because an
  # admin may have left work open on an excluded page on purpose.
  defp open_first(%{assigns: %{scan: scan, pages: pages}} = socket, number)
       when is_posted_status(scan.status) do
    case Enum.find(pages, &(to_string(&1.page.number) == number)) do
      %{page: page} ->
        first = socket.assigns.flags |> page_flags(page) |> List.first()
        socket |> assign(page_number: page.number) |> select(first && flag_ref(first))

      nil ->
        select(socket, nil)
    end
  end

  defp open_first(socket, _number), do: select(socket, List.first(socket.assigns.queue))

  @impl Phoenix.LiveView
  def render(assigns) do
    current = Map.get(assigns.index, assigns.ref)
    flag = current_flag(assigns.flags, assigns.ref)

    dup_match =
      case current do
        {:duplicate, flag} -> Map.fetch!(assigns.dup_pages, flag.duplicate.id)
        _ -> nil
      end

    assigns = assign_page_work(assigns)

    assigns =
      assign(assigns,
        card_open?: current != nil and editable?(assigns.scan, current),
        current: current,
        flag: flag,
        group_left: flag && group_left(assigns.work, flag.kind),
        match: dup_match,
        missed_amount_ref: missed_amount_ref(current, assigns.pages),
        threshold: Settings.get(:review_threshold),
        reasons: PostingRules.exclusion_options(),
        compare_ref: compare_ref(assigns.work, assigns.page_number),
        price_count: Template.price_box_count(),
        cash_count: Template.cash_paid_box_count()
      )

    ~H"""
    <div
      id="review"
      phx-hook=".ReviewFocus"
      phx-window-keydown="escape"
      phx-key="Escape"
      class="rv space-y-4"
    >
      <header class="flex flex-wrap items-start gap-x-4 gap-y-2">
        <div class="mr-auto min-w-0">
          <h1 class="rv-title">{@scan.original_file_name}</h1>
          <p id="scan-meta" class="rv-meta">
            <span>Collection date {long_date(@scan.collected_on)}</span>
            <span>{plural(@scan.page_count, "page", "pages")}</span>
            <span :if={@scan.uploaded_at}>
              Uploaded {long_time(@scan.uploaded_at)} by {person(@scan.uploaded_by)}
            </span>
          </p>
        </div>
        <div class="flex items-center gap-3">
          <span
            id="review-status"
            class={["rv-status", if(@open?, do: "is-review", else: "is-posted")]}
          >
            {if @open?, do: "In review", else: "Posted"}
          </span>
          <span :if={@open?} id="flags-left" class="text-sm text-base-content/70">
            {plural(@to_check, "flag", "flags")} left
          </span>
          <button
            :if={@open?}
            id="post-scan"
            type="button"
            class="rv-btn-primary rv-press"
            disabled={@flags != []}
            aria-describedby="post-checklist"
            phx-click="open_post"
          >
            Post scan
          </button>
        </div>
      </header>

      <ChathamsWeb.ScanComponents.files_expired
        :if={@scan.status == "expired"}
        scan={@scan}
        id="files-expired"
      />
      <div :if={@scan.posted_at} id="posted-banner" class="rv-banner">
        <b>Scan posted by {person(@scan.posted_by)} on {long_time(@scan.posted_at)}.</b>
        {posted_banner_text(@scan, @pages, @flags)}
      </div>

      <div class="grid items-stretch gap-4 lg:grid-cols-[minmax(0,1fr)_20rem]">
        <div class="min-w-0 space-y-3">
          <nav class="rv-pages" aria-label="Pages">
            <.page_card
              :for={%{page: page, rows: rows} <- @pages}
              page={page}
              rows={rows}
              flags={@flags}
              current?={page.number == @page_number}
            />
          </nav>

          <div :if={@open? or @to_settle != []} id="flag-bar" class="rv-bar">
            <span><b>{@to_check}</b> to check</span>
            <span :if={@flag} id="current-flag" class="rv-bar-current">
              <span class="rv-num is-current">{@numbers[@ref]}</span>
              <span class="truncate">{flag_place(@flag)}</span>
              <span :if={@flag.box && @flag.score} class="text-base-content/60">
                {format_score(@flag.score)}
              </span>
            </span>
            <span class="ml-auto flex gap-1.5">
              <button
                id="flag-previous"
                type="button"
                class="rv-btn rv-press"
                phx-click="step"
                phx-value-by="-1"
              >
                Previous
              </button>
              <button
                id="flag-next"
                type="button"
                class="rv-btn rv-press"
                phx-click="step"
                phx-value-by="1"
              >
                Next
              </button>
            </span>
            <span class="text-base-content/70">{group_counts(@work)}</span>
          </div>

          <section
            :for={%{page: page, rows: rows} <- @pages}
            :if={page.number == @page_number}
            id={"page-#{page.number}"}
            class="space-y-3"
            aria-label={"Page #{page.number}"}
          >
            <div class="rv-toolbar">
              <span class="mr-auto text-base-content/70">Arrow keys move between boxes.</span>
              <button
                :if={(@open? or @settling?) and @compare_ref}
                id="compare-pages"
                type="button"
                class="rv-link rv-press"
                phx-click="compare_pages"
                phx-value-ref={@compare_ref}
              >
                Compare pages
              </button>
              <button
                :if={@open? and is_nil(page.excluded_at)}
                id="exclude-page"
                type="button"
                class="rv-link rv-press"
                phx-click="open_exclude"
                phx-value-page={page.id}
              >
                Exclude page…
              </button>
            </div>
            <div :if={page.excluded_at} id={"page-excluded-#{page.number}"} class="rv-note-bar">
              <span class="rv-chip is-grey">
                Excluded: {PostingRules.exclusion_label(page.exclusion_reason)}
              </span>
              <span>
                {if page.exclusion_note, do: "#{page.exclusion_note}. "}Nothing on this page changes a balance.
              </span>
              <button
                :if={@open? or @settling?}
                id="include-page"
                type="button"
                class="rv-btn rv-press ml-auto"
                aria-describedby={@settling? && "include-effect"}
                phx-click="include_page"
                phx-value-page={page.id}
              >
                Include page again
              </button>
            </div>
            <div :if={@settling?} id="include-work" class="rv-card-text">
              <p id="include-effect">{include_effect(@scan, page)}</p>
              <p :if={@to_settle != []} id="include-needs" class="mt-2 font-semibold">
                Settle these before you include it:
              </p>
              <ul
                :if={@to_settle != []}
                id="include-items"
                aria-labelledby="include-needs"
                class="mt-1 flex flex-wrap gap-x-5 gap-y-1"
              >
                <li :for={flag <- @to_settle}>
                  <button
                    id={"settle-#{flag_ref(flag)}"}
                    type="button"
                    class="rv-link rv-press underline"
                    aria-current={@ref == flag_ref(flag) && "true"}
                    phx-click="select"
                    phx-value-ref={flag_ref(flag)}
                  >
                    {flag_label(flag)}
                  </button>
                </li>
              </ul>
            </div>
            <p :if={page.status != "ok"} class="rv-note-bar">
              The corner markers were not found, so nothing on this page was read.
            </p>

            <div class={["rv-sheet", page.excluded_at && @to_settle == [] && "is-excluded"]}>
              <div class="rv-sheet-title">
                <span>{sheet_header(@sheet.shop, rows)}</span>
                <span>{long_date(@scan.collected_on)}, page {page.number}</span>
                <span class="rv-qr is-large" aria-hidden="true"></span>
              </div>
              <div class="rv-grid" aria-hidden="true">
                <span class="rv-sheet-head">{@sheet.purchases}</span>
                <span class="rv-sheet-head is-cash">{@sheet.cash_paid}</span>
                <span :for={n <- 1..@price_count} class="rv-colnum">{n}</span>
                <span
                  :for={n <- 1..@cash_count}
                  class={["rv-colnum", n == 1 && "is-cash-start"]}
                >
                  {n}
                </span>
              </div>
              <div
                :for={%{row: row, boxes: boxes} <- rows}
                id={"row-#{page.number}-#{row.number}"}
                class="rv-row"
              >
                <button
                  type="button"
                  id={"row-ref-r-#{row.id}"}
                  class="rv-row-head"
                  aria-current={to_string(row_current?(@current, row))}
                  phx-click="select"
                  phx-value-ref={"r-#{row.id}"}
                >
                  <span class="rv-row-num">{row.number}</span>
                  <span :if={row.kind == "printed"} class="rv-qr" aria-hidden="true"></span>
                  <i :if={blank_row?(row, boxes)} class="rv-row-blank">Blank row</i>
                  <b :if={!blank_row?(row, boxes)} class="rv-row-name">{row_name(row)}</b>
                  <span :if={!blank_row?(row, boxes)} class="rv-row-sid">
                    {row.staff_sid || row.sid}
                  </span>
                  <span
                    :if={n = @numbers["r-#{row.id}"]}
                    class={["rv-num", @ref == "r-#{row.id}" && "is-current"]}
                  >
                    {n}
                  </span>
                </button>
                <div class="rv-grid">
                  <button
                    :for={{ref, label, box} <- cells(row, boxes)}
                    type="button"
                    id={"box-#{ref}"}
                    tabindex={if(@ref == ref, do: "0", else: "-1")}
                    aria-label={label}
                    aria-pressed={to_string(@ref == ref)}
                    class={[
                      "rv-box",
                      box_class(box, @ref == ref, Map.has_key?(@numbers, ref), @threshold)
                    ]}
                    phx-click="select"
                    phx-keydown="move"
                    phx-value-ref={ref}
                  >
                    <.box_ink box={box} />
                    <span :if={n = @numbers[ref]} class={["rv-num", @ref == ref && "is-current"]}>
                      {n}
                    </span>
                  </button>
                </div>
              </div>
            </div>
          </section>
        </div>

        <aside class="rv-panel" aria-label="Current box and posting">
          <div id="flag-card" class="rv-panel-card">
            <.card
              current={@current}
              scan={@scan}
              ref={@ref}
              open?={@card_open?}
              empty_text={@empty_text}
              draft={@draft}
              amount_error={@amount_error}
              row_error={@row_error}
              owners={@owners}
              owner_query={@owner_query}
              owners_replaced?={@owners_replaced?}
              directory_unavailable?={@directory_unavailable?}
              missed_amount_ref={@missed_amount_ref}
              staff_form={@staff_form}
              flag={@flag}
              number={@numbers[@ref]}
              group_left={@group_left}
              match={@match}
              threshold={@threshold}
              audit_context={@audit_context}
            />
          </div>

          <section id="will-post" class="rv-willpost">
            <button
              id="will-post-toggle"
              type="button"
              class="rv-willpost-toggle"
              phx-click="toggle_will_post"
              aria-expanded={to_string(@will_post_open)}
            >
              <span class="font-semibold">{if @open?, do: "Will post", else: "Posted"}</span>
              <span id="will-post-line" class="ml-auto">
                <b>{purchase_count(@will_post.purchases)}</b>, {Money.format(
                  @will_post.purchase_total
                )}
              </span>
              <.icon
                name="hero-chevron-down-mini"
                class={["rv-chevron size-4", !@will_post_open && "is-closed"]}
              />
            </button>
            <div :if={@will_post_open} id="will-post-detail" class="space-y-3">
              <dl class="rv-totals">
                <dt>Purchases</dt>
                <dd>{@will_post.purchases}, {Money.format(@will_post.purchase_total)}</dd>
                <dt>Cash payments</dt>
                <dd>{@will_post.cash_payments}, {Money.format(@will_post.cash_total)}</dd>
                <dt>Staff whose balances change</dt>
                <dd>{@will_post.staff}</dd>
                <dt>Excluded pages</dt>
                <dd id="will-post-excluded">{excluded_text(@will_post.excluded_pages)}</dd>
              </dl>
              <ul :if={@open?} id="post-checklist" class="rv-checklist">
                <li
                  :for={{id, text, done?} <- checklist(@flags)}
                  id={"check-#{id}"}
                  class={done? && "is-done"}
                >
                  <span class="rv-check-icon" aria-hidden="true">{if done?, do: "✓", else: "!"}</span>
                  {text}
                </li>
              </ul>
              <p :if={@open?} id="post-note" class="rv-post-note">
                {if @flags == [],
                  do: "Balances change only when you post.",
                  else: post_off_text(@to_check)}
              </p>
            </div>
          </section>
        </aside>
      </div>

      <div
        :if={@post_confirm}
        id="post-dialog"
        role="dialog"
        aria-modal="true"
        class="fixed inset-0 z-50 grid place-items-center bg-black/40"
      >
        <div class="w-96 rounded-xl bg-base-100 p-6 space-y-3">
          <h2 class="text-lg font-semibold">Post this scan?</h2>
          <p>
            This posts: {purchase_count(@will_post.purchases)}, {Money.format(
              @will_post.purchase_total
            )}; {cash_payment_count(@will_post.cash_payments)}, {Money.format(@will_post.cash_total)}; balances change for {@will_post.staff} staff.
          </p>
          <p id="post-excluded">Excluded pages: {excluded_text(@will_post.excluded_pages)}</p>
          <ul :if={@blockers != []} id="post-blockers" class="text-error text-sm">
            <li :for={blocker <- @blockers}>{blocker_text(blocker)}</li>
          </ul>
          <div class="flex justify-end gap-2">
            <button type="button" class="rv-btn rv-press" phx-click="close_dialog">Cancel</button>
            <button
              id="post-confirm"
              type="button"
              class="rv-btn-primary rv-press"
              phx-click="post"
            >
              Post scan
            </button>
          </div>
        </div>
      </div>

      <div
        :if={@exclude}
        id="exclude-dialog"
        role="dialog"
        aria-modal="true"
        class="fixed inset-0 z-50 grid place-items-center bg-black/40"
      >
        <.form
          for={@exclude}
          id="exclude-form"
          phx-submit="exclude_page"
          class="w-96 rounded-xl bg-base-100 p-6 space-y-3"
        >
          <h2 class="text-lg font-semibold">Exclude page</h2>
          <input type="hidden" name={@exclude[:page].name} value={@exclude[:page].value} />
          <.input field={@exclude[:reason]} type="select" label="Reason" options={@reasons} />
          <.input field={@exclude[:note]} type="text" label="Note" />
          <div class="flex justify-end gap-2">
            <button type="button" class="rv-btn rv-press" phx-click="close_dialog">Cancel</button>
            <button type="submit" class="rv-btn-primary rv-press">Exclude page</button>
          </div>
        </.form>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".ReviewFocus">
        export default {
          mounted() {
            this.handleEvent("review:focus", ({id}) => {
              const el = document.getElementById(id)
              if (!el) return
              el.focus()
              if (el.select) el.select()
            })
          }
        }
      </script>
    </div>
    """
  end

  # Before Post the work is every flag of the scan. After Post it is only what
  # blocks including the excluded page on screen.
  defp assign_page_work(assigns) do
    open? = assigns.scan.status == "in_review"
    shown = Enum.find_value(assigns.pages, &(&1.page.number == assigns.page_number && &1.page))
    settling? = shown != nil and settling_page?(assigns.scan, shown)
    to_settle = if settling?, do: page_flags(assigns.flags, shown), else: []

    assign(assigns,
      open?: open?,
      settling?: settling?,
      to_settle: to_settle,
      work: if(open?, do: assigns.flags, else: to_settle),
      to_check: if(open?, do: assigns.to_check, else: length(to_settle)),
      empty_text: empty_text(open?, settling?, to_settle)
    )
  end

  attr :page, :map, required: true, doc: "the scan page"
  attr :rows, :list, required: true, doc: "the page's rows with their boxes"
  attr :flags, :list, required: true, doc: "the scan's open flags"
  attr :current?, :boolean, required: true, doc: "whether the sheet shows this page"

  defp page_card(assigns) do
    assigns = assign(assigns, :state, page_state(assigns.page, assigns.flags))

    ~H"""
    <button
      id={"page-chip-#{@page.number}"}
      type="button"
      class="rv-page-card rv-press"
      aria-current={@current? && "page"}
      phx-click="show_page"
      phx-value-number={@page.number}
    >
      <span class="flex items-center justify-between gap-2">
        <span class="font-semibold">Page {@page.number}</span>
        <span class={["rv-chip", page_tone(@state)]}>{@state}</span>
      </span>
      <span id={"page-name-#{@page.number}"} class="rv-page-name">
        {page_name(@page, @rows, @flags)}
      </span>
    </button>
    """
  end

  attr :box, :any, required: true, doc: "a ledger box, or an empty cell tuple"

  # The cut search split this box's ink, so the dashed line goes where the
  # reader cut it, between the characters on either side.
  defp box_ink(%{box: %{review_state: "open", cuts: [_ | _]}} = assigns) do
    assigns = assign(assigns, :glyphs, glyphs(assigns.box))

    ~H"""
    <span class="rv-ink">
      <span :for={g <- @glyphs}>
        <span
          :if={g.cut?}
          class="rv-cut"
          aria-hidden="true"
        ></span>{g.glyph}
      </span>
    </span>
    """
  end

  defp box_ink(assigns) do
    ~H"""
    <span class="rv-ink">{box_text(@box)}</span>
    """
  end

  attr :number, :integer, default: nil, doc: "the flag's number, when the item is flagged"
  attr :title, :string, required: true, doc: "where the item is on the scan"
  attr :staff, :string, default: nil, doc: "the row's staff name and sid"

  defp card_head(assigns) do
    ~H"""
    <div class="rv-card-head">
      <span :if={@number} class="rv-num is-current is-large">{@number}</span>
      <div class="min-w-0">
        <h2 id="card-title" class="rv-card-title">{@title}</h2>
        <p :if={@staff} id="card-staff" class="text-sm text-base-content/70">{@staff}</p>
      </div>
    </div>
    """
  end

  attr :current, :any, required: true
  attr :scan, :map, required: true
  attr :ref, :string
  attr :open?, :boolean
  attr :empty_text, :string, doc: "what to do next when no item is open"
  attr :draft, :string
  attr :amount_error, :string
  attr :row_error, :string
  attr :owners, :list
  attr :owner_query, :string
  attr :owners_replaced?, :boolean, doc: "whether Enter just replaced the owners on screen"
  attr :directory_unavailable?, :boolean, doc: "whether the Directory search failed"

  attr :missed_amount_ref, :string,
    default: nil,
    doc: "the box to open from a row without amounts"

  attr :staff_form, Phoenix.HTML.Form, doc: "the staff details typed for the open row"
  attr :flag, :any
  attr :number, :integer
  attr :group_left, :integer
  attr :match, :any
  attr :threshold, :any
  attr :audit_context, :any, required: true, doc: "the acting admin, for audit entries"

  defp card(%{current: nil} = assigns) do
    ~H"""
    <p id="card-empty" class="rv-card-text">{@empty_text}</p>
    """
  end

  defp card(%{current: {:box, page, row, box}} = assigns) do
    assigns =
      assign(assigns,
        page: page,
        row: row,
        box: box,
        crop: crop(assigns.scan, page, row, box),
        glyphs: glyphs(box)
      )

    ~H"""
    <.card_head
      number={@number}
      title={"Page #{@page.number}, row #{@row.number}, #{box_name(@box)}"}
      staff={staff_line(@row)}
    />
    <p :if={@flag} id="flag-meaning" class="rv-card-text">
      <b>{group_title(@flag.kind)}</b>, {@group_left} to check. {flag_meaning(@flag, @threshold)}
    </p>
    <div id="box-crop" class="rv-crop">
      <div :if={@crop} class="relative">
        <img src={@crop.src} alt={"Handwriting in #{box_name(@box)}"} class="block max-w-full" />
        <span
          :for={{cut, i} <- Enum.with_index(@box.cuts || [])}
          id={"cut-#{i}"}
          class="rv-crop-cut"
          style={"left: #{cut / @crop.width * 100}%"}
        />
      </div>
      <p :if={!@crop} class="text-xs text-base-content/60">No image of this box.</p>
      <ol id="box-characters" class="rv-readout" aria-label="Characters read">
        <li :for={g <- @glyphs} class={["rv-glyph", g.cut? && "is-cut"]}>
          <span class="rv-glyph-char">{g.glyph}</span>
          <span
            :if={g.score}
            class={["rv-glyph-score", g.score < @threshold && "is-low", g.lowest? && "is-lowest"]}
          >
            {format_score(g.score)}
          </span>
        </li>
      </ol>
    </div>
    <p id="box-state" class="rv-card-text">
      Read as <b>{read_text(@box)}</b>{lowest_text(@box)}. {state_label(@box)}
    </p>
    <.amount_form
      :if={@open?}
      ref={@ref}
      draft={@draft}
      base={base_amount(@box)}
      amount_error={@amount_error}
    />
    <div :if={@open?} class="rv-actions">
      <button
        id="mark-empty"
        type="button"
        class="rv-link is-strong rv-press"
        phx-click="mark"
        phx-value-ref={@ref}
        phx-value-as="empty"
      >
        Mark box empty
      </button>
      <button
        id="mark-unreadable"
        type="button"
        class="rv-link is-strong rv-press"
        phx-click="mark"
        phx-value-ref={@ref}
        phx-value-as="unreadable"
      >
        Mark unreadable
      </button>
    </div>
    """
  end

  defp card(%{current: {:empty, page, row, kind, number}} = assigns) do
    assigns = assign(assigns, page: page, row: row, name: box_name(kind, number))

    ~H"""
    <.card_head
      title={"Page #{@page.number}, row #{@row.number}, #{@name}"}
      staff={staff_line(@row)}
    />
    <p class="rv-card-text">This box was read as empty.</p>
    <.amount_form :if={@open?} ref={@ref} draft={@draft} base={nil} amount_error={@amount_error} />
    """
  end

  defp card(%{current: {:row, page, row}} = assigns) do
    assigns = assign(assigns, page: page, row: row)

    ~H"""
    <.card_head
      number={@number}
      title={"Page #{@page.number}, row #{@row.number}"}
      staff={staff_line(@row)}
    />
    <p :if={@flag} id="flag-meaning" class="rv-card-text">
      <b>{group_title(@flag.kind)}</b>, {@group_left} to check. {flag_meaning(@flag, @threshold)}
    </p>
    <ol id="sid-cells" class="rv-sidcells" aria-label="Sid characters read">
      <li :for={cell <- @row.cells || []} class="rv-sidcell">
        <span class="rv-glyph-char">{cell["char"]}</span>
        <span class={["rv-glyph-score", cell["score"] < @threshold && "is-low"]}>
          {format_score(cell["score"])}
        </span>
      </li>
    </ol>
    <p id="row-owner" class="rv-card-text">
      {row_name(@row)}, <span class="font-mono">{@row.staff_sid || @row.sid}</span>
    </p>
    <p :if={@row_error} id="row-error" class="text-sm text-error">{@row_error}</p>
    <p :if={@missed_amount_ref} id="row-without-amounts" class="rv-card-text">
      This row has no amounts, so there is no staff member to match.
    </p>
    <button
      :if={@open? and @missed_amount_ref}
      id="enter-missed-amount"
      type="button"
      class="rv-btn rv-press"
      phx-click="select"
      phx-value-ref={@missed_amount_ref}
    >
      Enter a missed amount
    </button>
    <div :if={@open? and is_nil(@missed_amount_ref)} class="space-y-3">
      <p :if={@directory_unavailable?} id="directory-unavailable" role="alert" class="rv-card-text">
        The Directory is unavailable. Showing local staff only.
      </p>
      <.form
        for={%{}}
        id="owner-search"
        phx-auto-recover="ignore"
        phx-change="search_owners"
        phx-submit="pick_first_owner"
        class="space-y-1"
      >
        <input type="hidden" name="shown_query" value={@owner_query} />
        <label class="rv-label" for="owner-query">Search the Directory by sid or name</label>
        <input
          id="owner-query"
          name="query"
          value={@owner_query}
          class="input input-sm w-full"
          phx-debounce="200"
          autocomplete="off"
        />
        <p id="owner-search-hint" role="status" class="text-xs text-base-content/70">
          {owner_search_hint(@owners_replaced?, @owners, @directory_unavailable?)}
        </p>
      </.form>
      <ul id="owners" class="space-y-1">
        <li :for={{owner, i} <- Enum.with_index(@owners)}>
          <button
            id={"owner-#{i}"}
            type="button"
            class="rv-owner rv-press"
            phx-click="pick_owner"
            phx-value-ref={@ref}
            phx-value-sid={owner.sid}
          >
            <span>{owner.name} <span class="font-mono">{owner.sid}</span></span>
            <span class="rv-chip is-grey">
              {if owner.source == :staff, do: "Staff", else: "Directory"}
            </span>
          </button>
        </li>
      </ul>
      <.form
        for={@staff_form}
        id="create-staff"
        phx-change="draft_staff"
        phx-submit="create_staff"
        class="space-y-2"
        aria-labelledby="create-staff-title"
        novalidate
      >
        <p id="create-staff-title" class="rv-label">Create staff (not in Directory)</p>
        <input type="hidden" name="ref" value={@ref} />
        <.staff_field field={@staff_form[:first_name]} label="First name" />
        <.staff_field field={@staff_form[:last_name]} label="Last name" />
        <.staff_field field={@staff_form[:sid]} label="Sid" class="font-mono" />
        <button type="submit" class="rv-btn rv-press">Create staff</button>
      </.form>
    </div>
    """
  end

  defp card(%{current: {:duplicate, flag}, match: match} = assigns) do
    assigns = assign(assigns, dup: flag.duplicate, page: flag.page, match: match)

    ~H"""
    <.card_head number={@number} title={"Page #{@page.number} looks like a duplicate"} />
    <p id="duplicate-match" class="rv-card-text">
      {@dup.match_share}% of its boxes match page {@match.number} of {@match.scan.original_file_name}.
      Posted, its amounts would count twice.
    </p>
    <p :if={@open? and not is_nil(@page.excluded_at)} id="keep-effect" class="rv-card-text">
      {keep_effect(@page)}
    </p>
    <div :if={@open?}>
      <.live_component
        module={ChathamsWeb.Admin.DuplicateCompare}
        id={"duplicate-compare-#{@dup.id}"}
        scan={@scan}
        duplicate={@dup}
        audit_context={@audit_context}
      />
    </div>
    """
  end

  defp card(%{current: {:page, page}} = assigns) do
    assigns = assign(assigns, page: page)

    ~H"""
    <.card_head number={@number} title={"Page #{@page.number} was not read"} />
    <p class="rv-card-text">
      The corner markers were not found. Exclude the page, or upload a better scan.
    </p>
    <button
      :if={@open? and is_nil(@page.excluded_at)}
      id="page-flag-exclude"
      type="button"
      class="rv-btn rv-press"
      phx-click="open_exclude"
      phx-value-page={@page.id}
    >
      Exclude page…
    </button>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :class, :string, default: nil

  defp staff_field(assigns) do
    ~H"""
    <div>
      <label for={@field.id} class="rv-label">{@label}</label>
      <input
        id={@field.id}
        name={@field.name}
        value={@field.value}
        class={["input input-sm w-full", @class, @field.errors != [] && "input-error"]}
        autocomplete="off"
        phx-debounce="200"
        required
        aria-invalid={@field.errors != [] && "true"}
        aria-describedby={@field.errors != [] && "#{@field.id}-error"}
      />
      <p :if={@field.errors != []} id={"#{@field.id}-error"} class="text-sm text-error">
        <span :for={error <- @field.errors} class="block">{translate_error(error)}</span>
      </p>
    </div>
    """
  end

  attr :ref, :string
  attr :draft, :string
  attr :base, :any
  attr :amount_error, :string

  defp amount_form(assigns) do
    ~H"""
    <.form for={%{}} id="amount-form" phx-change="draft" phx-submit="commit" class="rv-amount">
      <input type="hidden" name="ref" value={@ref} />
      <label for={"amount-#{@ref}"} class="rv-label">Amount</label>
      <div class="rv-amount-row">
        <span class="rv-amount-field">
          <span aria-hidden="true">$</span>
          <input
            id={"amount-#{@ref}"}
            name="amount"
            value={@draft}
            inputmode="decimal"
            autocomplete="off"
            aria-describedby="amount-hint"
          />
        </span>
        <button id="commit" type="submit" class="rv-btn-primary rv-press">
          {commit_label(@draft, @base)}
        </button>
      </div>
      <p :if={@amount_error} id="amount-error" class="text-sm text-error">{@amount_error}</p>
      <p id="amount-hint" class="text-sm text-base-content/70">
        Type the amount if it is wrong, then press Enter.
      </p>
    </.form>
    """
  end

  ## Events

  @impl Phoenix.LiveView
  def handle_event("select", %{"ref" => ref}, socket), do: {:noreply, select(socket, ref)}

  def handle_event("move", %{"key" => key, "ref" => ref}, socket)
      when key in ~w(ArrowLeft ArrowRight ArrowUp ArrowDown) do
    target = neighbour(socket.assigns, ref, key) || ref
    {:noreply, socket |> select(target) |> push_event("review:focus", %{id: "box-#{target}"})}
  end

  def handle_event("move", _params, socket), do: {:noreply, socket}

  def handle_event("escape", _params, %{assigns: %{post_confirm: true}} = socket),
    do: {:noreply, assign(socket, post_confirm: false)}

  def handle_event("escape", _params, %{assigns: %{exclude: %{}}} = socket),
    do: {:noreply, assign(socket, exclude: nil)}

  # The duplicate compare view is a child LiveComponent that also listens for
  # Escape on the window. One press must close it without also dropping the
  # admin's place, so the parent leaves a duplicate flag selected.
  def handle_event("escape", _params, socket) do
    case Map.get(socket.assigns.index, socket.assigns.ref) do
      {:duplicate, _flag} -> {:noreply, socket}
      _other -> {:noreply, select(socket, nil)}
    end
  end

  def handle_event("step", %{"by" => by}, socket) do
    queue = work_queue(socket.assigns)
    index = Enum.find_index(queue, &(&1 == socket.assigns.ref)) || -1
    count = length(queue)
    target = if count > 0, do: Enum.at(queue, Integer.mod(index + String.to_integer(by), count))
    {:noreply, select(socket, target)}
  end

  def handle_event("show_page", %{"number" => number}, socket),
    do: {:noreply, assign(socket, page_number: String.to_integer(number))}

  # The compare view lives in the duplicate's card, so the toolbar link selects
  # that flag first and then opens the compare view inside it.
  def handle_event("compare_pages", %{"ref" => ref}, socket) do
    {:duplicate, flag} = Map.fetch!(socket.assigns.index, ref)

    send_update(ChathamsWeb.Admin.DuplicateCompare,
      id: "duplicate-compare-#{flag.duplicate.id}",
      action: :open
    )

    {:noreply, select(socket, ref)}
  end

  # A reconnect replays the form that was open before it, and a second Enter or
  # click can arrive after the first moved on. All name an item no longer open.
  def handle_event(event, %{"ref" => ref}, %{assigns: %{ref: open_ref}} = socket)
      when event in ["draft", "commit", "mark", "pick_owner", "draft_staff", "create_staff"] and
             ref != open_ref,
      do: {:noreply, socket}

  def handle_event("draft", %{"amount" => amount}, socket),
    do: {:noreply, assign(socket, draft: amount, amount_error: nil)}

  def handle_event("commit", %{"ref" => ref, "amount" => amount}, socket) do
    scan = socket.assigns.scan

    result =
      case Map.get(socket.assigns.index, ref) do
        {:box, _page, _row, box} ->
          commit_box(scan, box, amount)

        {:empty, _page, row, kind, number} ->
          Ledger.add_box_amount(scan, row, kind, number, amount)
      end

    decided(socket, result)
  end

  def handle_event("mark", %{"as" => as}, socket) do
    {:box, _page, _row, box} = Map.fetch!(socket.assigns.index, socket.assigns.ref)

    result =
      case as do
        "empty" -> Ledger.mark_box_empty(socket.assigns.scan, box)
        "unreadable" -> Ledger.mark_box_unreadable(socket.assigns.scan, box)
      end

    decided(socket, result)
  end

  def handle_event("search_owners", %{"query" => query}, socket),
    do: {:noreply, search_owners(socket, query)}

  # A submit cancels the debounced search for the last keys typed, so the owners
  # on screen can belong to earlier text. `shown_query` is the text they match.
  def handle_event(
        "pick_first_owner",
        %{"query" => query, "shown_query" => query},
        %{assigns: %{owner_query: query}} = socket
      ) do
    case socket.assigns.owners do
      [] -> {:noreply, socket}
      [owner | _] -> pick_owner(socket, owner)
    end
  end

  def handle_event("pick_first_owner", %{"query" => query}, socket),
    do: {:noreply, socket |> search_owners(query) |> assign(:owners_replaced?, true)}

  # The results can change between the click and its arrival, so the click names
  # the person and not a place in the list.
  def handle_event("pick_owner", %{"sid" => sid}, socket) do
    case Enum.find(socket.assigns.owners, &(&1.sid == sid)) do
      nil ->
        {:noreply,
         put_flash(socket, :error, "The search results changed. Choose the owner again.")}

      owner ->
        pick_owner(socket, owner)
    end
  end

  def handle_event("draft_staff", params, socket) do
    edited = List.last(params["_target"] || [])

    errors =
      Enum.reject(socket.assigns.staff_form.errors, fn {field, _} ->
        Atom.to_string(field) == edited
      end)

    {:noreply, assign(socket, staff_form: staff_form(params, errors))}
  end

  def handle_event("create_staff", %{"ref" => ref} = params, socket) do
    {:row, _page, row} = Map.fetch!(socket.assigns.index, ref)

    attrs =
      params
      |> Map.take(~w(first_name last_name sid))
      |> Map.new(fn {k, v} -> {String.to_existing_atom(k), v} end)

    case Ledger.create_staff_for_row(socket.assigns.scan, row, attrs) do
      {:error, %Ecto.Changeset{errors: errors}} ->
        {:noreply, staff_rejected(socket, params, errors)}

      result ->
        decided(socket, result)
    end
  end

  def handle_event("open_exclude", %{"page" => page_id}, socket) do
    form = to_form(%{"page" => page_id, "reason" => "duplicate", "note" => ""}, as: :exclusion)
    {:noreply, assign(socket, exclude: form)}
  end

  def handle_event("exclude_page", %{"exclusion" => params}, socket) do
    page = find_page(socket.assigns.pages, params["page"])
    note = if params["note"] == "", do: nil, else: params["note"]
    opts = [note: note, audit_context: socket.assigns.audit_context]

    with %{} = page <- page,
         {:ok, reason} <- PostingRules.parse_exclusion_reason(params["reason"]) do
      case Ledger.exclude_page(socket.assigns.scan, page, reason, opts) do
        {:ok, _page} ->
          {:noreply, socket |> assign(exclude: nil) |> load() |> advance()}

        {:error, :not_found} ->
          {:noreply, page_missing(socket)}

        {:error, :note_required} ->
          errors = [note: {"Describe the reason.", []}]

          {:noreply,
           assign(socket,
             exclude: to_form(params, as: :exclusion, errors: errors, action: :validate)
           )}
      end
    else
      nil -> {:noreply, page_missing(socket)}
      _invalid_reason -> {:noreply, assign(socket, exclude: nil)}
    end
  end

  def handle_event("include_page", %{"page" => page_id}, socket) do
    case find_page(socket.assigns.pages, page_id) do
      nil ->
        {:noreply, page_missing(socket)}

      page ->
        case Ledger.include_page(socket.assigns.scan, page,
               audit_context: socket.assigns.audit_context
             ) do
          {:ok, page} ->
            {:noreply, included(socket, page)}

          {:error, :not_found} ->
            {:noreply, page_missing(socket)}

          {:error, {:blocked, _blockers}} ->
            socket = reload(socket)
            left = page_flags(socket.assigns.flags, page)
            first = List.first(left)

            {:noreply,
             socket
             |> put_flash(:error, still_excluded_text(page, left))
             |> select(first && flag_ref(first))}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "The page could not be included.")}
        end
    end
  end

  def handle_event("toggle_will_post", _params, socket),
    do: {:noreply, update(socket, :will_post_open, &(!&1))}

  def handle_event("open_post", _params, socket),
    do: {:noreply, assign(socket, post_confirm: true, blockers: [])}

  def handle_event("close_dialog", _params, socket),
    do: {:noreply, assign(socket, post_confirm: false, exclude: nil)}

  def handle_event("post", _params, socket) do
    case Ledger.post_scan(socket.assigns.scan, audit_context: socket.assigns.audit_context) do
      {:ok, scan} ->
        scan = Scans.get_scan_for_review!(scan.id)
        {:noreply, socket |> assign(scan: scan, post_confirm: false) |> load()}

      {:error, {:blocked, blockers}} ->
        {:noreply, socket |> assign(blockers: blockers) |> load()}

      {:error, {:not_in_review, scan}} ->
        {:noreply,
         socket
         |> assign(scan: Scans.get_scan_for_review!(scan.id), post_confirm: false)
         |> load()}
    end
  end

  ## Info

  @impl Phoenix.LiveView
  def handle_info({:duplicate_decided, %{page: %{excluded_at: nil} = page}}, socket),
    do: {:noreply, included(socket, page)}

  def handle_info({:duplicate_decided, %{page: %{excluded_at: _} = page}}, socket) do
    socket = reload(socket)
    text = still_excluded_text(page, page_flags(socket.assigns.flags, page))
    {:noreply, socket |> put_flash(:info, "Decision saved. " <> text) |> advance()}
  end

  def handle_info({:duplicate_decided, _flag}, socket),
    do: {:noreply, socket |> load() |> advance()}

  ## State

  # Another admin may have posted the scan since this screen opened.
  defp reload(socket) do
    socket |> assign(scan: Scans.get_scan_for_review!(socket.assigns.scan.id)) |> load()
  end

  defp page_missing(socket) do
    socket
    |> assign(exclude: nil)
    |> put_flash(:error, "That page no longer exists on this scan.")
    |> reload()
  end

  defp included(socket, page) do
    socket = socket |> clear_flash() |> reload()

    if is_posted_status(socket.assigns.scan.status) do
      socket
      |> put_flash(
        :info,
        "Page #{page.number} included. Its amounts now count in staff balances."
      )
      |> select(nil)
      |> push_event("review:focus", %{id: "page-chip-#{page.number}"})
    else
      socket
    end
  end

  defp load(socket) do
    scan = socket.assigns.scan
    pages = Ledger.list_review_pages(scan)
    flag_lists = flag_lists(scan, pages)
    flags = Enum.concat(flag_lists)
    refs = flags |> Enum.map(&flag_ref/1) |> Enum.uniq()
    queue = Enum.uniq(Map.get(socket.assigns, :queue, []) ++ refs)

    dup_pages =
      for %Flag{kind: :duplicate_page, duplicate: dup} <- flags, into: %{} do
        {dup.id, Scans.get_page_with_scan!(dup.matching_page_id)}
      end

    assign(socket,
      pages: pages,
      flags: flags,
      to_check: length(refs),
      numbers: number_refs(flag_lists),
      queue: queue,
      index: build_index(pages, flags),
      will_post: Ledger.will_post(scan),
      dup_pages: dup_pages,
      page_number: Map.get(socket.assigns, :page_number, 1)
    )
  end

  # Each list is numbered from 1. Before Post the whole scan is one piece of
  # work; after Post each excluded page is settled on its own.
  defp flag_lists(%{status: status} = scan, pages) when is_posted_status(status) do
    for %{page: page} <- pages, settling_page?(scan, page) do
      Ledger.list_excluded_page_flags(scan, page)
    end
  end

  defp flag_lists(scan, _pages), do: [Ledger.list_flags(scan)]

  defp number_refs(flag_lists) do
    for flags <- flag_lists,
        {ref, number} <- flags |> Enum.map(&flag_ref/1) |> Enum.uniq() |> Enum.with_index(1),
        into: %{},
        do: {ref, number}
  end

  # Nothing was read on a page without corner markers, so it has nothing to
  # settle and can never be included.
  defp settling_page?(scan, page) do
    is_posted_status(scan.status) and not is_nil(page.excluded_at) and page.status == "ok"
  end

  defp editable?(%{status: "in_review"}, _current), do: true
  defp editable?(scan, {:duplicate, flag}), do: settling_page?(scan, flag.page)

  defp editable?(scan, current) do
    page = page_of(current)
    settling_page?(scan, page) and Ledger.page_editable?(scan, page)
  end

  defp page_flags(flags, page),
    do: flags |> Enum.filter(&(&1.page.id == page.id)) |> Enum.uniq_by(&flag_ref/1)

  # After Post the admin settles one page and then includes it, so moving
  # between flags stays on the page on screen.
  defp work_queue(%{scan: %{status: status}} = assigns) when is_posted_status(status) do
    Enum.filter(assigns.queue, fn ref ->
      current = Map.get(assigns.index, ref)
      current && page_of(current).number == assigns.page_number
    end)
  end

  defp work_queue(%{queue: queue}), do: queue

  defp select(socket, ref) do
    current = ref && Map.get(socket.assigns.index, ref)

    socket =
      assign(socket,
        ref: current && ref,
        draft: draft_for(current),
        amount_error: nil,
        row_error: nil,
        owner_query: "",
        owners: [],
        owners_replaced?: false,
        directory_unavailable?: false,
        staff_form: staff_form_for(current)
      )

    socket = if current, do: assign(socket, page_number: page_of(current).number), else: socket
    socket = if match?({:row, _, _}, current), do: search_for_row(socket, current), else: socket

    if current && ref && editable?(socket.assigns.scan, current),
      do: push_event(socket, "review:focus", %{id: focus_id(current, ref, socket.assigns.pages)}),
      else: socket
  end

  defp search_for_row(socket, {:row, _page, row}) do
    search_owners(socket, row.sid || "")
  end

  defp search_owners(socket, query) do
    %{owners: owners, directory_unavailable?: directory_unavailable} =
      Ledger.search_row_owners(query)

    assign(socket,
      owner_query: query,
      owners: owners,
      owners_replaced?: false,
      directory_unavailable?: directory_unavailable
    )
  end

  defp staff_form_for({:row, _page, row}), do: staff_form(%{"sid" => sid_guess(row)}, [])
  defp staff_form_for(_current), do: staff_form(%{}, [])

  defp staff_form(params, errors) do
    params
    |> Map.take(~w(first_name last_name sid))
    |> to_form(id: "create-staff", errors: errors)
  end

  defp staff_rejected(socket, params, errors) do
    form = staff_form(params, Enum.map(errors, &staff_error/1))
    first = Enum.find([:first_name, :last_name, :sid], &(form[&1].errors != []))

    socket
    |> assign(staff_form: form)
    |> push_event("review:focus", %{id: form[first].id})
  end

  defp staff_error({:sid, {message, opts}}) do
    if opts[:constraint] == :unique,
      do: {:sid, {"A staff member already has this sid.", []}},
      else: {:sid, {message, opts}}
  end

  defp staff_error(error), do: error

  defp decided(socket, {:ok, _record}),
    do: {:noreply, socket |> clear_flash() |> load() |> advance()}

  defp decided(socket, {:error, :posted}),
    do: {:noreply, socket |> put_flash(:error, "This scan is already posted.") |> reload()}

  defp decided(socket, {:error, %Ecto.Changeset{}}),
    do: {:noreply, assign(socket, amount_error: "Type an amount like 4.80.")}

  defp decided(socket, {:error, _reason}),
    do: {:noreply, put_flash(socket, :error, "That could not be saved.")}

  # Moves to the next undecided flag after the current one, preferring flags
  # that are still open over boxes already marked unreadable.
  defp advance(socket) do
    %{ref: ref, numbers: numbers, index: index, scan: scan} = socket.assigns
    queue = work_queue(socket.assigns)
    position = Enum.find_index(queue, &(&1 == ref)) || -1
    {after_ref, before_ref} = Enum.split(queue, position + 1)
    candidates = Enum.filter(after_ref ++ before_ref, &Map.has_key?(numbers, &1))

    next =
      Enum.find(candidates, &(not unreadable?(Map.get(index, &1)))) || List.first(candidates)

    socket = select(socket, next)

    if is_nil(next) and is_posted_status(scan.status),
      do: push_event(socket, "review:focus", %{id: "include-page"}),
      else: socket
  end

  defp pick_owner(socket, owner) do
    {:row, _page, row} = Map.fetch!(socket.assigns.index, socket.assigns.ref)

    result =
      case owner.source do
        :staff -> Ledger.match_row(socket.assigns.scan, row, owner.staff)
        :directory -> Ledger.import_row_from_directory(socket.assigns.scan, row, owner.entry)
      end

    case result do
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, row_error: changeset_message(changeset))}

      _result ->
        decided(socket, result)
    end
  end

  defp changeset_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join(", ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  defp commit_box(scan, box, amount) do
    base = base_amount(box)

    case Decimal.parse(String.trim(amount)) do
      {typed, ""} when base != nil ->
        if Decimal.equal?(typed, base) and box.review_state in ["open", "unreadable", "confirmed"],
          do: Ledger.confirm_box(scan, box),
          else: Ledger.save_box_amount(scan, box, amount)

      _other ->
        Ledger.save_box_amount(scan, box, amount)
    end
  end

  ## Index of everything that can be opened

  defp build_index(pages, flags) do
    boxes =
      for %{page: page, rows: rows} <- pages, %{row: row, boxes: boxes} <- rows, reduce: %{} do
        acc ->
          acc = Map.put(acc, "r-#{row.id}", {:row, page, row})

          Enum.reduce(cells(row, boxes), acc, fn
            {ref, _label, {:empty, kind, number}}, acc ->
              Map.put(acc, ref, {:empty, page, row, kind, number})

            {ref, _label, box}, acc ->
              Map.put(acc, ref, {:box, page, row, box})
          end)
      end

    Enum.reduce(flags, boxes, fn
      %Flag{kind: :duplicate_page} = flag, acc ->
        Map.put(acc, flag_ref(flag), {:duplicate, flag})

      %Flag{kind: :page_flag, page: page} = flag, acc ->
        Map.put(acc, flag_ref(flag), {:page, page})

      _flag, acc ->
        acc
    end)
  end

  defp cells(row, boxes) do
    price = for n <- 1..Template.price_box_count(), do: cell(row, boxes, :price_box, Purchase, n)

    cash =
      for n <- 1..Template.cash_paid_box_count(),
          do: cell(row, boxes, :cash_paid_box, CashPaidBoxRead, n)

    price ++ cash
  end

  defp cell(row, boxes, kind, schema, n) do
    case Enum.find(boxes, &(&1.__struct__ == schema and &1.number == n)) do
      nil ->
        {"e-#{row.id}-#{kind}-#{n}", "Row #{row.number}, #{box_name(kind, n)}, empty",
         {:empty, kind, n}}

      box ->
        {box_ref(box), "Row #{row.number}, #{box_name(box)}", box}
    end
  end

  defp neighbour(%{pages: pages, page_number: page_number}, ref, key) do
    %{rows: rows} = Enum.find(pages, &(&1.page.number == page_number))

    grid =
      Enum.map(rows, fn %{row: row, boxes: boxes} -> Enum.map(cells(row, boxes), &elem(&1, 0)) end)

    row_i = Enum.find_index(grid, &(ref in &1))
    col_i = row_i && Enum.find_index(Enum.at(grid, row_i), &(&1 == ref))

    case {row_i, key} do
      {nil, _key} -> nil
      {_, "ArrowLeft"} -> Enum.at(Enum.at(grid, row_i), max(col_i - 1, 0))
      {_, "ArrowRight"} -> Enum.at(Enum.at(grid, row_i), col_i + 1)
      {0, "ArrowUp"} -> nil
      {_, "ArrowUp"} -> grid |> Enum.at(row_i - 1) |> Enum.at(col_i)
      {_, "ArrowDown"} -> grid |> Enum.at(row_i + 1, []) |> Enum.at(col_i)
    end
  end

  defp flag_ref(%Flag{box: %Purchase{id: id}}), do: "p-#{id}"
  defp flag_ref(%Flag{box: %CashPaidBoxRead{id: id}}), do: "c-#{id}"
  defp flag_ref(%Flag{kind: :handwritten_sid, row: row}), do: "r-#{row.id}"
  defp flag_ref(%Flag{kind: :duplicate_page, duplicate: dup}), do: "d-#{dup.id}"
  defp flag_ref(%Flag{kind: :page_flag, page: page}), do: "g-#{page.id}"

  defp box_ref(%Purchase{id: id}), do: "p-#{id}"
  defp box_ref(%CashPaidBoxRead{id: id}), do: "c-#{id}"

  defp page_of({:box, page, _, _}), do: page
  defp page_of({:empty, page, _, _, _}), do: page
  defp page_of({:row, page, _}), do: page
  defp page_of({:duplicate, flag}), do: flag.page
  defp page_of({:page, page}), do: page

  # A row without amounts needs no owner, so the way on is to one of its boxes.
  defp missed_amount_ref({:row, page, row}, pages) do
    %{rows: rows} = Enum.find(pages, &(&1.page.id == page.id))
    %{boxes: boxes} = Enum.find(rows, &(&1.row.id == row.id))

    if Enum.all?(boxes, &(&1.review_state == "empty")) do
      [{ref, _label, _box} | _] = cells(row, boxes)
      ref
    end
  end

  defp missed_amount_ref(_current, _pages), do: nil

  defp focus_id({:box, _, _, _}, ref, _pages), do: "amount-#{ref}"
  defp focus_id({:empty, _, _, _, _}, ref, _pages), do: "amount-#{ref}"

  defp focus_id({:row, _, _} = current, _ref, pages),
    do: if(missed_amount_ref(current, pages), do: "enter-missed-amount", else: "owner-query")

  defp focus_id(_current, _ref, _pages), do: "flag-card"

  defp draft_for({:box, _, _, box}), do: amount_string(base_amount(box))
  defp draft_for(_current), do: ""

  defp unreadable?({:box, _, _, %{review_state: "unreadable"}}), do: true
  defp unreadable?(_current), do: false

  defp current_flag(flags, ref), do: Enum.find(flags, &(flag_ref(&1) == ref))

  defp scan_id(id) do
    case Integer.parse(id) do
      {number, ""} -> number
      _not_a_number -> -1
    end
  end

  defp find_page(pages, id) do
    case Integer.parse(to_string(id)) do
      {number, ""} -> Enum.find_value(pages, fn %{page: page} -> page.id == number && page end)
      _not_a_number -> nil
    end
  end

  ## Crops

  defp crop(scan, page, row, box) do
    kind = if match?(%Purchase{}, box), do: :price_box, else: :cash_paid_box

    case Scans.box_crop(scan, page.number, row.number, kind, box.number) do
      {:ok, bytes} ->
        %{src: "data:image/png;base64," <> Base.encode64(bytes), width: png_width(bytes)}

      _missing ->
        nil
    end
  end

  defp png_width(<<_sig::binary-8, _len::32, "IHDR", width::32, _rest::binary>>) when width > 0,
    do: width

  defp png_width(_bytes), do: 1

  ## Text

  defp base_amount(%{review_state: state, amount: amount})
       when is_posting_review_state(state),
       do: amount

  defp base_amount(%{read_amount: read}), do: read

  defp commit_label(draft, base) do
    case Decimal.parse(String.trim(draft || "")) do
      {typed, ""} ->
        if base && Decimal.equal?(typed, base),
          do: "Confirm #{amount_string(base)}",
          else: "Save #{draft |> String.trim()}"

      _other ->
        "Save"
    end
  end

  defp amount_string(nil), do: ""
  defp amount_string(%Decimal{} = d), do: d |> Decimal.round(2) |> Decimal.to_string(:normal)

  defp purchase_count(1), do: "1 purchase"
  defp purchase_count(n), do: "#{n} purchases"

  defp cash_payment_count(1), do: "1 cash payment"
  defp cash_payment_count(n), do: "#{n} cash payments"

  defp box_name(%Purchase{number: n}), do: box_name(:price_box, n)
  defp box_name(%CashPaidBoxRead{number: n}), do: box_name(:cash_paid_box, n)
  defp box_name(:price_box, n), do: "price box #{n}"
  defp box_name(:cash_paid_box, n), do: "cash paid box #{n}"

  defp box_text({:empty, _kind, _n}), do: ""
  defp box_text(%{review_state: "empty"}), do: "–"
  defp box_text(%{review_state: "unreadable"}), do: "?"
  defp box_text(box), do: amount_string(base_amount(box))

  defp box_class({:empty, kind, n}, selected?, _flagged?, _threshold),
    do: [selected? && "is-current", cash_start(kind, n)]

  defp box_class(box, selected?, flagged?, threshold) do
    [
      selected? && "is-current",
      cash_start(box),
      flagged? && tint(box, threshold),
      box.review_state == "empty" && "is-marked-empty"
    ]
  end

  defp cash_start(%CashPaidBoxRead{number: n}), do: cash_start(:cash_paid_box, n)
  defp cash_start(_box), do: nil
  defp cash_start(:cash_paid_box, 1), do: "is-cash-start"
  defp cash_start(_kind, _n), do: nil

  # Two weak characters make a misread likely, so the box is tinted as a
  # stronger warning than one weak character or a cut.
  defp tint(%{review_state: "unreadable"}, _threshold), do: "is-unreadable"

  defp tint(box, threshold) do
    if Enum.count(box.characters || [], &(score(&1) < threshold)) >= 2,
      do: "is-doubtful",
      else: "is-flagged"
  end

  defp blank_row?(%{kind: "blank"}, []), do: true
  defp blank_row?(_row, _boxes), do: false

  defp row_current?({:box, _page, %{id: id}, _box}, %{id: id}), do: true
  defp row_current?({:empty, _page, %{id: id}, _kind, _n}, %{id: id}), do: true
  defp row_current?({:row, _page, %{id: id}}, %{id: id}), do: true
  defp row_current?(_current, _row), do: false

  defp state_label(%{review_state: "open"}), do: "Needs a check."
  defp state_label(%{review_state: "confirmed", amount: a}), do: "Confirmed #{amount_string(a)}."
  defp state_label(%{review_state: "saved", amount: a}), do: "Saved #{amount_string(a)}."
  defp state_label(%{review_state: "empty"}), do: "Marked empty."

  defp state_label(%{review_state: "unreadable"}),
    do: "Marked unreadable: type a value or mark it empty."

  defp read_text(%{read_amount: %Decimal{} = read}), do: amount_string(read)

  defp read_text(box) do
    case Enum.map_join(box.characters || [], &char/1) do
      "" -> "?"
      text -> text
    end
  end

  defp lowest_text(%{characters: [_ | _] = characters}),
    do: ", lowest character #{characters |> Enum.map(&score/1) |> Enum.min() |> format_score()}"

  defp lowest_text(_box), do: ""

  # Pairs each digit of the read amount with its character's score, in reading
  # order. The decimal point was never a character, so it has no score. A cut
  # at x splits before the first character at or right of x.
  defp glyphs(box) do
    characters = box.characters || []
    splits = MapSet.new(box.cuts || [], fn cut -> Enum.count(characters, &(x_px(&1) < cut)) end)
    scores = Enum.map(characters, &score/1)
    lowest = Enum.min(scores, fn -> nil end)

    box
    |> read_text()
    |> String.graphemes()
    |> Enum.map_reduce({scores, 0, false}, &glyph(&1, &2, splits, lowest))
    |> elem(0)
  end

  defp glyph(g, {scores, digit, marked?}, splits, lowest) when g in ~w(0 1 2 3 4 5 6 7 8 9) do
    {score, rest} = List.pop_at(scores, 0)
    lowest? = not marked? and score != nil and score == lowest
    cut? = digit > 0 and MapSet.member?(splits, digit)

    {%{glyph: g, score: score, cut?: cut?, lowest?: lowest?},
     {rest, digit + 1, marked? or lowest?}}
  end

  defp glyph(g, acc, _splits, _lowest),
    do: {%{glyph: g, score: nil, cut?: false, lowest?: false}, acc}

  defp x_px(%{"x_px" => x}), do: x
  defp x_px(%{x_px: x}), do: x

  defp char(%{"char" => c}), do: c
  defp char(%{char: c}), do: c
  defp score(%{"score" => s}), do: s
  defp score(%{score: s}), do: s

  defp format_score(nil), do: ""
  defp format_score(score), do: :erlang.float_to_binary(score / 1, decimals: 2)

  defp row_name(%{staff: %{first_name: first, last_name: last}}), do: "#{first} #{last}"
  defp row_name(%{kind: "blank"}), do: "Blank row"
  defp row_name(_row), do: "No staff matched"

  defp sid_guess(%{sid: sid}) when is_binary(sid),
    do: if(String.contains?(sid, "?"), do: "", else: sid)

  defp sid_guess(_row), do: ""

  defp owner_search_hint(true, [], true), do: "No local staff matches this text."

  defp owner_search_hint(true, [], _directory_unavailable),
    do: "No staff or Directory entry matches this text."

  defp owner_search_hint(true, _owners, _directory_unavailable),
    do: "These results are new. Press Enter again to match the first result."

  defp owner_search_hint(false, _owners, _directory_unavailable),
    do: "Press Enter to match the first result."

  defp flag_label(%Flag{kind: kind} = flag), do: "#{@groups[kind].label}: #{flag_place(flag)}"

  defp flag_place(%Flag{page: page, row: row, box: box}) when not is_nil(box),
    do: "Page #{page.number}, row #{row.number}, #{box_name(box)}"

  defp flag_place(%Flag{page: page, row: row}) when not is_nil(row),
    do: "Page #{page.number}, row #{row.number}"

  defp flag_place(%Flag{page: page}), do: "Page #{page.number}"

  defp group_title(kind), do: @groups[kind].title

  defp group_left(flags, kind),
    do: flags |> Enum.filter(&(&1.kind == kind)) |> Enum.uniq_by(&flag_ref/1) |> length()

  defp flag_meaning(
         %Flag{kind: :low_score_amount, box: %{review_state: "unreadable"}},
         _threshold
       ),
       do:
         "The box has ink the reader could not read as an amount. Type a value or mark it empty."

  defp flag_meaning(%Flag{kind: :low_score_amount}, threshold),
    do:
      "One character scored under #{format_score(threshold)}. Check the read against the handwriting."

  defp flag_meaning(%Flag{kind: :cut_split_box}, _threshold),
    do: "The handwriting crossed a box line, so the amount was read in two pieces."

  defp flag_meaning(%Flag{kind: :handwritten_sid}, _threshold),
    do: "The sid on this row did not match a staff member for sure."

  defp flag_meaning(%Flag{kind: :page_flag}, _threshold),
    do: "The corner markers were not found."

  defp group_counts(flags) do
    counts = Enum.frequencies_by(flags, & &1.kind)

    for({kind, %{short: {one, many}}} <- @groups, n = counts[kind], do: plural(n, one, many))
    |> Enum.join(", ")
  end

  defp checklist(flags) do
    refs = fn pred -> flags |> Enum.filter(pred) |> Enum.uniq_by(&flag_ref/1) end
    count = fn pred -> length(refs.(pred)) end
    unreadable = count.(&match?(%Flag{box: %{review_state: "unreadable"}}, &1))

    low =
      count.(
        &(&1.kind == :low_score_amount and not match?(%{review_state: "unreadable"}, &1.box))
      )

    cut = count.(&(&1.kind == :cut_split_box))
    sids = count.(&(&1.kind == :handwritten_sid))
    duplicates = refs.(&(&1.kind == :duplicate_page))
    unread = count.(&(&1.kind == :page_flag))

    [
      {"low-score", to_check(low, "low-score amount", "low-score amounts"), low == 0},
      {"cut-split", to_check(cut, "cut-split box", "cut-split boxes"), cut == 0},
      {"unreadable", unreadable_text(unreadable), unreadable == 0},
      {"sids", sids_text(sids), sids == 0},
      {"duplicates", duplicates_text(duplicates), duplicates == []},
      {"pages", unread_text(unread), unread == 0}
    ]
  end

  defp to_check(0, _one, many), do: "No #{many} to check"
  defp to_check(n, one, many), do: "#{plural(n, one, many)} to check"

  defp unreadable_text(0), do: "No boxes marked unreadable"
  defp unreadable_text(1), do: "1 box marked unreadable: type a value or mark it empty"
  defp unreadable_text(n), do: "#{n} boxes marked unreadable: type values or mark them empty"

  defp sids_text(0), do: "Every handwritten sid matched to staff"

  defp sids_text(n),
    do: "#{plural(n, "handwritten sid", "handwritten sids")} not matched to staff"

  defp duplicates_text([]), do: "No duplicate pages to decide"
  defp duplicates_text([flag]), do: "Page #{flag.page.number} duplicate not decided"

  defp duplicates_text(flags),
    do: "Pages #{Enum.map_join(flags, ", ", & &1.page.number)} duplicates not decided"

  defp unread_text(0), do: "No pages without corner markers"
  defp unread_text(n), do: "#{plural(n, "page", "pages")} without corner markers"

  defp plural(1, one, _many), do: "1 #{one}"
  defp plural(n, _one, many), do: "#{n} #{many}"

  defp post_off_text(1), do: "Post scan is off until 1 item is done."
  defp post_off_text(n), do: "Post scan is off until #{n} items are done."

  defp blocker_text({:open_flag, flag}), do: flag_label(flag)
  defp blocker_text({:undecided_duplicate, _dup}), do: "A duplicate page is not decided."
  defp blocker_text({:row_without_staff, row}), do: "Row #{row.number} has no staff member."

  defp still_excluded_text(page, []), do: "Page #{page.number} is still excluded."

  defp still_excluded_text(page, left) do
    "Page #{page.number} is still excluded. Left to settle: " <>
      Enum.map_join(left, "; ", &flag_label/1) <> "."
  end

  defp posted_banner_text(scan, pages, flags) do
    case for %{page: page} <- pages, settling_page?(scan, page), do: page do
      [] ->
        "This scan is now read only."

      settling ->
        Enum.join(
          ["Its included pages are read only." | Enum.map(settling, &settling_text(&1, flags))],
          " "
        )
    end
  end

  defp settling_text(page, flags) do
    case length(page_flags(flags, page)) do
      0 ->
        "Page #{page.number} is excluded, with nothing left to settle."

      n ->
        items = plural(n, "item", "items")
        "Page #{page.number} is excluded, with #{items} to settle before you can include it."
    end
  end

  defp empty_text(true, _settling?, _to_settle),
    do: "No flags left. Open any box to check it, or post the scan."

  defp empty_text(false, false, _to_settle),
    do: "This scan is posted, so every box on this page is read only."

  defp empty_text(false, true, []),
    do: "Nothing is left to settle. Include the page, or leave it excluded."

  defp empty_text(false, true, _to_settle),
    do: "Choose an item to settle, or leave the page excluded."

  defp include_effect(scan, page) do
    if Ledger.page_editable?(scan, page),
      do:
        "This scan is posted. Including this page adds its purchases and cash payments to staff balances straight away.",
      else:
        "This page was posted before it was excluded, so its boxes are read only. Including it puts its amounts back in staff balances straight away. To change an amount, include the page and then correct it."
  end

  defp keep_effect(%{exclusion_reason: "duplicate"}),
    do:
      "Keep also includes this page when nothing else is left to settle. Its amounts then count in staff balances straight away."

  defp keep_effect(_page),
    do: "Keep settles this duplicate. The page stays excluded until you include it."

  defp page_state(%{excluded_at: at}, _flags) when not is_nil(at), do: "Excluded"

  defp page_state(page, flags) do
    page_flags = Enum.filter(flags, &(&1.page && &1.page.id == page.id))

    case page_flags |> Enum.map(&flag_ref/1) |> Enum.uniq() |> length() do
      0 -> "Done"
      n -> "#{n} to check"
    end
  end

  defp person(%{name: name}) when is_binary(name) and name != "", do: name
  defp person(%{email: email}), do: email
  defp person(_user), do: "an admin"

  defp long_date(%Date{} = date), do: Calendar.strftime(date, "%-d %b %Y")

  defp long_time(%DateTime{} = at),
    do: at |> DateTime.shift_zone!(Clock.zone()) |> Calendar.strftime("%-d %b %Y, %H:%M")

  defp staff_line(row), do: "#{row_name(row)}, #{row.staff_sid || row.sid}"

  defp excluded_text([]), do: "None"
  defp excluded_text(pages), do: Enum.map_join(pages, ", ", &"Page #{&1.number}")

  defp page_tone("Excluded"), do: "is-grey"
  defp page_tone("Done"), do: "is-ok"
  defp page_tone(_to_check), do: "is-flag"

  defp page_name(%{exclusion_reason: "duplicate"}, _rows, _flags), do: "Duplicate"
  defp page_name(%{status: status}, _rows, _flags) when status != "ok", do: "Not read"

  defp page_name(page, rows, flags) do
    if Enum.any?(flags, &(&1.kind == :duplicate_page and &1.page.id == page.id)),
      do: "Duplicate",
      else: sheet_kind(rows)
  end

  defp sheet_kind(rows) do
    if Enum.any?(rows, &(&1.row.kind == "printed")), do: "Staff sheet", else: "Blank sheet"
  end

  defp sheet_header(shop, []), do: shop
  defp sheet_header(shop, rows), do: "#{shop}, #{String.downcase(sheet_kind(rows))}"

  # Several duplicate flags are rare; the toolbar link prefers the one on the
  # page on screen, then the first.
  defp compare_ref(flags, page_number) do
    duplicates = Enum.filter(flags, &(&1.kind == :duplicate_page))
    flag = Enum.find(duplicates, &(&1.page.number == page_number)) || List.first(duplicates)
    flag && flag_ref(flag)
  end
end
