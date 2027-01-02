defmodule Chathams.Ledger do
  @moduledoc """
  The ledger: page reads become records, an admin decides the flags, and Post
  changes balances.

  This is test seam 2. Everything after Post reads balances through
  `balances/1`, and every later ticket calls the functions here rather than
  querying the tables.

  A balance is never stored. It is one shared query: confirmed purchases on
  posted scans, plus adjustments, minus payments. Purchases count by their
  scan's `collected_on`, payments by `received_on`, and adjustments by
  `entry_date`. The query takes an optional "as of" date so a report can show
  the balances at the end of a past period.

  Balances change only at Post. Review decisions set what will post; they do
  not count until the scan is posted. Cash paid boxes become cash payments in
  the same transaction.

  A page excluded with a reason drops out of every report, before or after
  Post, because every report uses the one balance query. Including the page
  again puts it back.

  Flags are derived from the read records, never stored. `list_flags/1`
  returns only the flags that still need a decision, in the spec's order.
  """

  import Ecto.Query, warn: false

  alias Blank.Audit
  alias Blank.Audit.AuditLog
  alias Chathams.Accounts
  alias Chathams.Accounts.Staff
  alias Chathams.Directory
  alias Chathams.Directory.Entry

  alias Chathams.Ledger.{
    Adjustment,
    CashCount,
    CashPaidBoxRead,
    Collection,
    CollectionHistory,
    DuplicateFlag,
    Flag,
    Payment,
    Period,
    Purchase,
    Row
  }

  alias Chathams.Clock
  alias Chathams.PostingRules
  alias Chathams.Repo
  alias Chathams.Scans.{Page, Scan}
  alias Chathams.Settings

  import Chathams.PostingRules, only: [is_exclusion_reason: 1, is_posted_status: 1]

  @posted_statuses PostingRules.posted_statuses()
  @readable_statuses ~w(in_review posted expired)
  @open_review_states ~w(open unreadable)
  @posting_review_states PostingRules.posting_review_states()

  # One transaction-scoped advisory lock shared by every Post, so two scans
  # holding the same sheet cannot both pass the duplicate recheck before
  # either has posted.
  @post_lock_key 0x43484154

  # The largest amount numeric(10,2) can store to the cent.
  @max_amount Decimal.new("99999999.99")

  @typedoc """
  A price box read or a cash paid box read, as the admin sees it in review.
  """
  @type box :: Purchase.t() | CashPaidBoxRead.t()

  @typedoc """
  A typed amount from the one review field. A string is parsed, so the
  LiveView can pass the field value through unchanged.
  """
  @type amount :: Decimal.t() | String.t()

  @typedoc """
  Why an admin excluded a page: `:duplicate`, `:blank_page`, `:unreadable`, or
  `:other`, which also requires a note.
  """
  @type exclusion_reason :: PostingRules.exclusion_reason()

  @typedoc """
  Options for `exclude_page/4`, `include_page/3` and `decide_duplicate/4`.

    * `:note` — required when the reason is `:other`, ignored otherwise.
    * `:audit_context` — who made the change. Defaults to a system actor.
  """
  @type exclusion_opts :: [note: String.t(), audit_context: AuditLog.t()]

  @typedoc """
  Options for `post_scan/2`.

    * `:audit_context` — who posted the scan. Defaults to a system actor.
  """
  @type post_opts :: [audit_context: AuditLog.t()]

  @typedoc """
  A reason Post is refused:

    * `{:open_flag, flag}` — a flag still needs a box, row or page decision.
    * `{:row_without_staff, row}` — a row with filled boxes has no staff member.
    * `{:undecided_duplicate, flag}` — a duplicate flag is still undecided.
  """
  @type blocker ::
          {:open_flag, Flag.t()}
          | {:row_without_staff, Row.t()}
          | {:undecided_duplicate, DuplicateFlag.t()}

  @type post_error :: {:not_in_review, Scan.t()} | {:blocked, [blocker()]}

  @type decision_error :: :posted | :not_found | Ecto.Changeset.t()

  @typedoc """
  One box position in a duplicate comparison: row number, box kind and box
  number.
  """
  @type comparison_box_key :: {pos_integer(), :price_box | :cash_paid_box, pos_integer()}

  @typedoc """
  How an earlier page's filled box appears on the page being compared:

    * `:match` — the same sid, box and amount appear on both pages.
    * `:differs` — the box holds a different amount on this page.
    * `:missing` — no box at that position on this page.
  """
  @type box_mark :: :match | :differs | :missing

  @typedoc """
  The two pages of a duplicate flag, ready for the compare view.

  `earlier_marks` covers every filled box of the earlier page, keyed by its
  position there. `current_marks` covers the boxes of this page that the
  earlier page accounts for, so the view can mark both sides. Amounts and read
  state come from the same fingerprint the match share used.
  `earlier_amounts` and `current_amounts` hold those amounts for every filled
  box, so the view shows what the marks compare.
  `earlier_changed` and `current_changed` hold the boxes an admin's decision
  makes count at another amount than that, or at nothing (`nil`).
  """
  @type duplicate_comparison :: %{
          page: Page.t(),
          matching_page: Page.t(),
          match_share: integer(),
          matched: non_neg_integer(),
          sample_count: non_neg_integer(),
          earlier_marks: %{comparison_box_key() => box_mark()},
          current_marks: %{comparison_box_key() => :match | :differs},
          earlier_amounts: %{comparison_box_key() => String.t()},
          current_amounts: %{comparison_box_key() => String.t()},
          earlier_changed: %{comparison_box_key() => String.t() | nil},
          current_changed: %{comparison_box_key() => String.t() | nil}
        }

  @type exclusion_error :: decision_error() | :note_required

  @typedoc """
  Why an inclusion is refused. `{:blocked, blockers}` means the page cannot
  pass the Post gates, so including it on a posted scan would post amounts no
  admin reviewed. The blockers name what to fix first, using the Post blocker
  shape.
  """
  @type include_error :: decision_error() | {:blocked, [blocker()]}

  @typedoc """
  Directory lookup results for one scan, keyed by sid.

  A sid the scan needs but that is absent was not looked up, because an earlier
  lookup failed. Treat it as unknown, never as `:not_found`.
  """
  @type directory_results :: %{String.t() => {:ok, Entry.t()} | {:error, term()}}

  @typedoc """
  Options for `ingest_scan/2`.

    * `:directory_lookups` - the scan's results from `directory_lookups/1`,
      resolved before the transaction opens. Resolved here before the
      transaction when omitted.
  """
  @type ingest_opts :: [directory_lookups: directory_results()]

  @doc """
  Turns the page reads stored on `scan` into ledger records.

  One row is written per read row, one purchase per filled price box and one
  cash paid box read per filled cash paid box. Flags are derived from those
  records, duplicate detection runs, and the scan stays in review.

  Call it once, after `Chathams.Scans` has stored the reading and before
  review. Directory lookups are resolved before the transaction opens, so the
  transaction makes no Directory call. It runs in one transaction.
  """
  @spec ingest_scan(Scan.t(), ingest_opts()) :: {:ok, Scan.t()} | {:error, Ecto.Changeset.t()}
  def ingest_scan(%Scan{} = scan, opts \\ []) do
    directory = Keyword.get_lazy(opts, :directory_lookups, fn -> scan_directory(scan) end)

    Repo.transaction(fn ->
      case lock_scan(scan.id) do
        nil ->
          Repo.rollback(:not_found)

        %Scan{} = locked ->
          ingest_locked_unless_posted(locked, directory)
      end
    end)
  end

  @doc """
  Resolves the Directory lookups `ingest_scan/2` needs for `reads`.

  `reads` holds the stored page read maps. Each distinct sid is looked up once.
  After the first failure other than `:not_found` no further sid is looked up,
  and the sids left out stay absent from the result so their rows remain for
  manual review instead of counting as unused.
  """
  @spec directory_lookups([map()]) :: directory_results()
  def directory_lookups(reads) when is_list(reads) do
    threshold = Settings.get(:review_threshold)

    reads
    |> Enum.flat_map(&(&1["rows"] || []))
    |> Enum.reduce_while(%{}, fn read, results ->
      case lookup_read_directory(read, threshold, results) do
        {:ok, results} -> {:cont, results}
        {:error, results} -> {:halt, results}
      end
    end)
  end

  defp scan_directory(%Scan{} = scan) do
    if posted?(scan) or ingested?(scan.id) do
      %{}
    else
      scan |> scan_pages() |> Enum.map(& &1.read) |> directory_lookups()
    end
  end

  defp ingest_locked_unless_posted(locked, directory) do
    if posted?(locked) or ingested?(locked.id),
      do: locked,
      else: ingest_locked_scan(locked, directory)
  end

  defp ingest_locked_scan(scan, directory) do
    scan = Repo.preload(scan, pages: from(p in Page, order_by: p.number))
    threshold = Settings.get(:review_threshold)

    Enum.each(scan.pages, fn page ->
      ingest_page!(page, threshold, directory)
    end)

    finish_ingest(scan)
  end

  defp ingested?(scan_id) do
    Repo.exists?(
      from r in Row,
        join: p in Page,
        on: p.id == r.page_id,
        where: p.scan_id == ^scan_id
    )
  end

  defp ingest_page!(page, threshold, directory) do
    Enum.each(page.read["rows"] || [], fn read ->
      row = insert_row!(page, read)
      filled? = insert_boxes!(row, read["boxes"] || [])
      auto_match_row(row, read, filled?, threshold, directory)
    end)
  end

  defp finish_ingest(scan) do
    case detect_duplicates(scan, :all) do
      :ok -> Repo.get!(Scan, scan.id)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  @doc """
  Ingests a scan's reads into ledger records unless it already has them.

  The review screen calls this when it mounts, so a scan whose reading was
  stored but never turned into rows still shows its flags. A second call finds
  the rows and does nothing, so it is safe to call on every mount.
  """
  @spec ensure_ingested(Scan.t()) :: :ok | {:error, Ecto.Changeset.t()}
  def ensure_ingested(%Scan{} = scan) do
    directory = scan_directory(scan)

    result =
      Repo.transaction(fn ->
        # Lock the scan so two review screens opening at once cannot both see
        # no rows and ingest the same reading twice.
        scan = Repo.get!(Scan, scan.id, lock: "FOR UPDATE")

        cond do
          posted?(scan) ->
            :ok

          ingested?(scan.id) ->
            :ok

          true ->
            # A caller's scan may carry an empty pages preload from before the
            # reading landed; ingest reloads the pages itself.
            ingest_locked(scan, directory)
        end
      end)

    case result do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp ingest_locked(scan, directory) do
    case ingest_scan(scan, directory_lookups: directory) do
      {:ok, _scan} -> :ok
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  @doc """
  Returns the flags that still need a decision, worst first.

  The order is page flags, then low-score amounts, then cut-split boxes, then
  handwritten sids, then duplicate pages. Inside a kind the worst score comes
  first: the lowest score for low-score and cut-split reads, the lowest cell
  score for a handwritten sid, the highest match share for a duplicate. Ties go
  by page, then row, then box.

  A decided flag and any flag on an excluded page does not appear. Post is
  allowed only when this list is empty.
  """
  @spec list_flags(Scan.t()) :: [Flag.t()]
  def list_flags(%Scan{} = scan) do
    scan
    |> scan_pages()
    |> flags_for(scan, [])
  end

  @doc """
  Returns what an admin must settle before `page`, an excluded page of `scan`,
  can be included: its open box, row and page flags, then its undecided
  duplicates, in the order of `list_flags/1`.

  `include_page/3` runs duplicate detection first, so it can still find a
  duplicate that is not listed here. An included page returns an empty list.
  """
  @spec list_excluded_page_flags(Scan.t(), Page.t()) :: [Flag.t()]
  def list_excluded_page_flags(%Scan{} = scan, %Page{id: page_id}) do
    scan
    |> scan_pages()
    |> Enum.filter(&(&1.id == page_id and &1.excluded_at != nil))
    |> flags_for(scan, [page_id])
  end

  defp scan_pages(%Scan{id: scan_id}) do
    Repo.all(from p in Page, where: p.scan_id == ^scan_id, order_by: p.number)
  end

  # `extra_ids` names excluded pages to treat as included, so an inclusion can
  # ask what would still block this page at Post.
  defp flags_for(pages, scan, extra_ids) do
    threshold = Settings.get(:review_threshold)
    pages_by_id = Map.new(pages, &{&1.id, &1})
    active? = fn page -> is_nil(page.excluded_at) or page.id in extra_ids end
    active_ids = for page <- pages, active?.(page), do: page.id

    rows =
      if active_ids == [] do
        []
      else
        Repo.all(from r in Row, where: r.page_id in ^active_ids)
      end

    rows_by_id = Map.new(rows, &{&1.id, &1})

    boxes =
      boxes_for(Purchase, Map.keys(rows_by_id)) ++
        boxes_for(CashPaidBoxRead, Map.keys(rows_by_id))

    boxes_by_row = Enum.group_by(boxes, & &1.row_id)

    page_flags =
      for page <- pages,
          page.status == "missing_markers",
          active?.(page) do
        {{0, page.number, 0, 0}, %Flag{kind: :page_flag, page: page, score: nil}}
      end

    box_flags =
      Enum.flat_map(boxes, fn box ->
        box_flags(box, rows_by_id, pages_by_id, threshold)
      end)

    sid_flags =
      for row <- rows,
          is_nil(row.staff_sid),
          row_posts_boxes?(Map.get(boxes_by_row, row.id, [])) do
        sid_flag(row, Map.fetch!(pages_by_id, row.page_id))
      end

    (page_flags ++ box_flags ++ sid_flags ++ duplicate_flags(scan, active_ids))
    |> Enum.sort_by(fn {key, _flag} -> key end)
    |> Enum.map(&elem(&1, 1))
  end

  @doc """
  Returns the two pages a duplicate flag joins, with the earlier page's boxes
  marked on both sides for the compare view.

  The marks use the same fingerprint as the match share: the earlier page's
  filled boxes at its read amounts when it is in review, or at its confirmed
  amounts when it is posted. `:match` means the same box, sid and amount is on
  both pages; `:differs` means the box position holds another amount; and
  `:missing` means the earlier box is not on this page.

  `matched` and `sample_count` are the counts behind `match_share`.
  """
  @spec duplicate_comparison(DuplicateFlag.t()) :: duplicate_comparison()
  def duplicate_comparison(%DuplicateFlag{} = duplicate) do
    page = Repo.get!(Page, duplicate.page_id)
    matching_page = Repo.get!(Page, duplicate.matching_page_id)

    earlier = page_boxes(matching_page.id, fingerprint_mode(scan_status(matching_page.scan_id)))
    current = page_boxes(page.id, include_fingerprint_mode(scan_status(page.scan_id)))
    {earlier_marks, current_marks, matched} = mark_boxes(earlier, current)
    earlier_amounts = amounts_by_box(earlier)
    current_amounts = amounts_by_box(current)

    %{
      page: page,
      matching_page: matching_page,
      match_share: duplicate.match_share,
      matched: matched,
      sample_count: length(earlier),
      earlier_marks: earlier_marks,
      current_marks: current_marks,
      earlier_amounts: earlier_amounts,
      current_amounts: current_amounts,
      earlier_changed: changed_amounts(matching_page.id, earlier_amounts),
      current_changed: changed_amounts(page.id, current_amounts)
    }
  end

  defp amounts_by_box(boxes), do: Map.new(boxes, &{box_key(&1), &1.amount})

  defp changed_amounts(page_id, compared) do
    counted = page_id |> page_boxes(:posting) |> amounts_by_box()

    for {key, _amount} <- Map.merge(compared, counted),
        counted[key] != compared[key],
        into: %{},
        do: {key, counted[key]}
  end

  @doc """
  Confirms the amount the reader saw in `box`.

  `box` may be a price box or a cash paid box. It posts as `read_amount`. A box
  with no read amount has nothing to confirm and returns an error.
  """
  @spec confirm_box(Scan.t(), box()) :: {:ok, box()} | {:error, decision_error()}
  def confirm_box(%Scan{} = scan, box) do
    scan_transaction(scan, fn scan ->
      with {:ok, box, page} <- fetch_box(scan, box),
           :ok <- editable(scan, page),
           {:ok, amount} <- parse_amount(box.read_amount) do
        update_box(box, %{review_state: "confirmed", amount: amount})
      end
    end)
  end

  @doc """
  Saves the amount the admin typed for `box`.

  This is the decision for a corrected read and the way out of a box marked
  unreadable. An empty, negative or unparseable amount is an error.
  """
  @spec save_box_amount(Scan.t(), box(), amount()) ::
          {:ok, box()} | {:error, decision_error()}
  def save_box_amount(%Scan{} = scan, box, amount) do
    scan_transaction(scan, fn scan ->
      with {:ok, box, page} <- fetch_box(scan, box),
           :ok <- editable(scan, page),
           {:ok, amount} <- parse_amount(amount) do
        update_box(box, %{review_state: "saved", amount: amount})
      end
    end)
  end

  @doc """
  Marks `box` empty, so the box posts no amount and makes no purchase or cash
  payment.
  """
  @spec mark_box_empty(Scan.t(), box()) :: {:ok, box()} | {:error, decision_error()}
  def mark_box_empty(%Scan{} = scan, box) do
    scan_transaction(scan, fn scan ->
      with {:ok, box, page} <- fetch_box(scan, box),
           :ok <- editable(scan, page) do
        update_box(box, %{review_state: "empty", amount: nil})
      end
    end)
  end

  @doc """
  Marks `box` unreadable.

  The box stays a flag until the admin saves a value or marks it empty, so
  nothing unread posts.
  """
  @spec mark_box_unreadable(Scan.t(), box()) :: {:ok, box()} | {:error, decision_error()}
  def mark_box_unreadable(%Scan{} = scan, box) do
    scan_transaction(scan, fn scan ->
      with {:ok, box, page} <- fetch_box(scan, box),
           :ok <- editable(scan, page) do
        update_box(box, %{review_state: "unreadable", amount: nil})
      end
    end)
  end

  @doc """
  Matches `row` to an existing staff member, given as a `Staff` or an sid.

  The sid is normalised to the stored form before the match. A row with no
  filled boxes needs no owner and is left alone.
  """
  @spec match_row(Scan.t(), Row.t(), Staff.t() | String.t()) ::
          {:ok, Row.t()} | {:error, decision_error()}
  def match_row(%Scan{} = scan, %Row{} = row, staff_or_sid) do
    scan_editable_row(scan, row, fn row -> match_row_staff(row, staff_or_sid) end)
  end

  defp match_row_staff(row, staff_or_sid) do
    case fetch_staff(staff_or_sid) do
      {:ok, staff} -> update_row(row, %{staff_sid: staff.sid})
      {:error, _} = error -> error
    end
  end

  @doc """
  Imports the chosen Directory entry and matches `row` to the imported staff
  member.

  The entry's sid, names and email are copied. If the row's read sid differs
  from the entry's sid, the row takes the entry's sid. When a staff member with
  that sid is already marked "not in Directory", that record is linked and the
  mark cleared.
  """
  @spec import_row_from_directory(Scan.t(), Row.t(), Entry.t()) ::
          {:ok, Row.t()} | {:error, decision_error()}
  def import_row_from_directory(%Scan{} = scan, %Row{} = row, %Entry{} = entry) do
    scan_editable_row(scan, row, fn row -> import_row_staff(row, entry) end)
  end

  defp import_row_staff(row, entry) do
    case import_entry(entry) do
      {:ok, staff} ->
        update_row(row, %{staff_sid: staff.sid, sid: Staff.normalize_sid(entry.sid)})

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Creates a staff member marked "not in Directory" and matches `row` to them.

  `attrs` holds the confirmed `:first_name`, `:last_name` and optional
  `:email`; it may also override the `:sid`. The row takes whichever sid the
  new staff member was created with.
  """
  @spec create_staff_for_row(Scan.t(), Row.t(), map()) ::
          {:ok, Row.t()} | {:error, decision_error()}
  def create_staff_for_row(%Scan{} = scan, %Row{} = row, attrs) do
    scan_editable_row(scan, row, fn row -> create_row_staff(row, attrs) end)
  end

  defp scan_editable_row(scan, row, action) do
    scan_transaction(scan, fn scan -> editable_row(scan, row, action) end)
  end

  defp editable_row(scan, row, action) do
    with {:ok, row, page} <- fetch_row(scan, row),
         :ok <- editable(scan, page) do
      if row_posts_boxes?(row), do: action.(row), else: {:ok, row}
    end
  end

  defp create_row_staff(row, attrs) do
    case Accounts.create_staff(staff_attrs(row, attrs)) do
      {:ok, staff} -> update_row(row, %{staff_sid: staff.sid, sid: staff.sid})
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc """
  Decides a duplicate flag.

  `:keep` leaves the page in the scan. `:exclude` excludes the page with the
  Duplicate reason. Either decision closes the flag. Options are
  `:audit_context`, the admin making the decision; a system actor is the
  default.

  On a posted scan, `:keep` also includes a page that was excluded as a
  duplicate. When something else still blocks that inclusion, the decision is
  stored and the page stays excluded. The returned flag then has its `page`
  loaded, so the caller can tell which of the two happened.
  """
  @spec decide_duplicate(Scan.t(), DuplicateFlag.t(), DuplicateFlag.decision(), exclusion_opts()) ::
          {:ok, DuplicateFlag.t()} | {:error, decision_error()}
  def decide_duplicate(%Scan{} = scan, %DuplicateFlag{} = duplicate_flag, decision, opts \\ [])
      when decision in [:keep, :exclude] do
    scan_transaction(
      scan,
      fn scan ->
        with {:ok, duplicate_flag, page} <- fetch_duplicate_flag(scan, duplicate_flag),
             :ok <- duplicate_decidable(scan, page) do
          apply_duplicate_decision(scan, page, decision, duplicate_flag, opts)
        end
      end,
      serialize_post: true
    )
  end

  defp apply_duplicate_decision(scan, page, :exclude, duplicate_flag, opts) do
    case exclude_page(scan, page, :duplicate, opts) do
      {:ok, _page} -> set_duplicate_decision(duplicate_flag, "exclude")
      {:error, _} = error -> error
    end
  end

  # On a posted scan the include gate reads the flag, so Keep must be visible
  # before the page is released. On an unposted scan include reopens the page's
  # flags, so the decision goes after it.
  defp apply_duplicate_decision(%Scan{status: status} = scan, page, :keep, duplicate_flag, opts)
       when is_posted_status(status) do
    case set_duplicate_decision(duplicate_flag, "keep") do
      {:ok, flag} -> release_kept_page(scan, page, opts, flag)
      error -> error
    end
  end

  defp apply_duplicate_decision(scan, page, :keep, duplicate_flag, opts) do
    case release_duplicate_page(scan, page, opts) do
      {:ok, _page} -> set_duplicate_decision(duplicate_flag, "keep")
      error -> error
    end
  end

  defp release_kept_page(scan, page, opts, flag) do
    case release_duplicate_page(scan, page, opts) do
      {:ok, page} -> {:ok, %{flag | page: page}}
      {:error, {:blocked, _blockers}} -> {:ok, %{flag | page: page}}
      error -> error
    end
  end

  @doc """
  Excludes `page` with a required reason.

  A note is required when the reason is `:other`. The page then counts in no
  balance and no report, whether the scan is before or after Post. An excluded
  page can be included again with `include_page/3`.

  Options are `:note` and `:audit_context`.
  """
  @spec exclude_page(Scan.t(), Page.t(), exclusion_reason(), exclusion_opts()) ::
          {:ok, Page.t()} | {:error, exclusion_error()}
  def exclude_page(%Scan{} = scan, %Page{} = page, reason, opts \\ [])
      when is_exclusion_reason(reason) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())

    scan_transaction(scan, fn scan ->
      with {:ok, page} <- fetch_page(scan, page),
           {:ok, note} <- exclusion_note(reason, Keyword.get(opts, :note)) do
        exclude_page_tx(scan, page, reason, note, audit_context)
      end
    end)
  end

  defp exclude_page_tx(scan, page, reason, note, audit_context) do
    attrs = %{
      excluded_at: exclusion_time(scan, page),
      excluded_by_id: actor_id(audit_context),
      exclusion_reason: to_string(reason),
      exclusion_note: note
    }

    case Repo.update(Page.changeset(page, attrs)) do
      {:ok, page} ->
        Audit.log!(audit_context, "app.page_excluded", %{
          page_id: page.id,
          reason: to_string(reason)
        })

        {:ok, page}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  # `posted_before_exclusion?/2` compares this time with `posted_at`. A repeated
  # exclusion therefore keeps the first time, and an exclusion after Post is
  # always the later of the two although both are stored to the second.
  defp exclusion_time(_scan, %Page{excluded_at: %DateTime{} = excluded_at}), do: excluded_at
  defp exclusion_time(%Scan{posted_at: nil}, _page), do: now()

  defp exclusion_time(%Scan{posted_at: posted_at}, _page),
    do: Enum.max([now(), DateTime.add(posted_at, 1)], DateTime)

  @doc """
  Includes an excluded page again.

  The page counts in every report again. Each duplicate pair is checked by
  its recorded flags before the current match share, preferring the flag on
  the page being included: an Exclude on that page reopens whatever the share
  is now, and a Keep stands, so a page an admin judged different is not asked
  again. A flag left open or excluded on the other page moves onto this page,
  so on a posted scan the inclusion blocks until decided and on a scan in
  review the question is listed and blocks Post. A pair with no flag is asked
  only when the higher of the two match shares meets the threshold; a page can
  be excluded and included again.

  Including runs duplicate detection for the page against every readable page
  before the gates, before and after Post. An open duplicate flag therefore
  blocks a posted scan's inclusion with `{:error, {:blocked, blockers}}` until
  an admin decides it; the flag stays on the excluded page. The inclusion is
  also refused when the page cannot pass the Post gates (an open flag, a row
  with filled boxes and no staff member, or an undecided duplicate), naming
  what to fix first; the page then stays excluded. Including an already
  included page does nothing and returns it.

  Including a page of a posted scan also puts back what Post did not write for
  it: unreviewed boxes are confirmed at their read amount, and the cash
  payments the page owes are written, as Post would have.

  Options are `:audit_context`.
  """
  @spec include_page(Scan.t(), Page.t(), exclusion_opts()) ::
          {:ok, Page.t()} | {:error, include_error()}
  def include_page(%Scan{} = scan, %Page{} = page, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())

    result =
      scan_transaction(
        scan,
        fn scan ->
          with {:ok, page} <- fetch_page(scan, page) do
            include_page_tx(scan, page, audit_context)
          end
        end,
        serialize_post: true
      )

    case result do
      {:ok, {:blocked, blockers}} -> {:error, {:blocked, blockers}}
      other -> other
    end
  end

  defp include_page_tx(%Scan{}, %Page{excluded_at: nil} = page, _audit_context),
    do: {:ok, page}

  # Detection and the gate share one transaction under the Post lock: a new
  # undecided flag commits with a refused inclusion, and no Post can commit
  # between the detection and the gate.
  defp include_page_tx(scan, page, audit_context) do
    detect_page_against_all(scan, page)

    case gate_page_inclusion(scan, page) do
      {:blocked, blockers} ->
        {:ok, {:blocked, blockers}}

      :ok ->
        attrs = %{
          excluded_at: nil,
          excluded_by_id: nil,
          exclusion_reason: nil,
          exclusion_note: nil
        }

        with {:ok, page} <- Repo.update(Page.changeset(page, attrs)) do
          restore_posted_page!(scan, page, audit_context)
          Audit.log!(audit_context, "app.page_included", %{page_id: page.id})
          {:ok, page}
        end
    end
  end

  # Post skips an excluded page, so nothing on it was gated or written. Ask
  # what Post would have asked had the page been included, before putting it
  # back, because after Post none of it can be repaired.
  defp gate_page_inclusion(%Scan{} = scan, page) do
    if posted?(scan) do
      case page_post_blockers(scan, page) do
        [] -> :ok
        blockers -> {:blocked, blockers}
      end
    else
      :ok
    end
  end

  # The row-linked cash payments are written only by Post, so a page excluded
  # before Post owes them. A page excluded after Post already has them: Post
  # writes all of a page's payments or none. Post also accepts a box it never
  # flagged at its read amount, so an inclusion does the same for the page.
  defp restore_posted_page!(%Scan{status: status} = scan, page, audit_context)
       when is_posted_status(status) do
    unless payments_for_page?(page) do
      confirm_page_open_boxes!(page)
      insert_cash_payments!(scan, audit_context, page.id)
    end
  end

  defp restore_posted_page!(_scan, _page, _audit_context), do: :ok

  defp payments_for_page?(%Page{id: page_id}) do
    Repo.exists?(
      from(payment in Payment,
        join: r in Row,
        on: r.id == payment.row_id,
        where: r.page_id == ^page_id
      )
    )
  end

  # A reading stored before rows existed still has to pass review: Post turns
  # its reads into rows and flags first, so it can never post an unreviewed
  defp post_in_review(locked, audit_context, directory) do
    locked = ingest_unreviewed!(locked, directory)
    run_duplicate_detection(locked, {:posted_since, locked.uploaded_at})

    case post_blockers(locked) do
      [] ->
        do_post(locked, audit_context)

      blockers ->
        # Newly found duplicate flags stay committed with the refusal
        # so the admin can decide them before trying Post again.
        {:blocked, blockers}
    end
  end

  # scan empty.
  defp ingest_unreviewed!(%Scan{id: scan_id} = scan, directory) do
    if ingested?(scan_id) do
      scan
    else
      case ingest_scan(scan, directory_lookups: directory) do
        {:ok, ingested} -> ingested
        {:error, reason} -> Repo.rollback(reason)
      end
    end
  end

  @doc """
  Posts `scan` in one transaction.

  Post first runs the duplicate check again against scans posted since upload.
  It is refused with `{:error, {:not_in_review, scan}}` unless the scan is in
  review, and with `{:error, {:blocked, blockers}}` while any flag is open, any
  row with filled boxes has no staff member, or any duplicate flag is
  undecided.

  On success it writes a cash payment for every cash paid box decided with a
  value, sets the posting admin and `posted_at`, and makes the scan read-only
  except for corrections and exclusions. Balances change here and nowhere else.
  """
  @spec post_scan(Scan.t(), post_opts()) :: {:ok, Scan.t()} | {:error, post_error()}
  def post_scan(%Scan{} = scan, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())
    directory = scan_directory(scan)

    result =
      Repo.transaction(fn ->
        acquire_post_lock!()

        case lock_scan(scan.id) do
          %Scan{status: "in_review"} = locked ->
            post_in_review(locked, audit_context, directory)

          %Scan{} = locked ->
            Repo.rollback({:not_in_review, locked})

          nil ->
            Repo.rollback({:not_in_review, scan})
        end
      end)

    case result do
      {:ok, {:blocked, blockers}} -> {:error, {:blocked, blockers}}
      other -> other
    end
  end

  @doc """
  Returns one staff member's balance, or zero when they have no entries.

  Reads `balances/1`, so it is the same query every report uses. `as_of` is
  inclusive; nil means everything to date.
  """
  @spec balance(Staff.t() | String.t(), Date.t() | nil) :: Decimal.t()
  def balance(staff_or_sid, as_of \\ nil) do
    Map.get(balances(as_of), sid_of(staff_or_sid), Decimal.new("0.00"))
  end

  @doc """
  The one balance query: net amount owed, one entry per staff member whose
  balance is not zero.

  Confirmed purchases on posted scans, plus adjustments, minus payments.
  Purchases count by their scan's `collected_on`, payments by `received_on`,
  adjustments by `entry_date`. `as_of` is inclusive; nil means to date. A
  missing key means zero.

  Purchases and cash payments on excluded pages never count, before or after
  Post. Every report, the staff statement, the portal and reminders call this
  function; none stores or recomputes a balance.
  """
  @spec balances(Date.t() | nil) :: %{String.t() => Decimal.t()}
  def balances(as_of \\ nil) do
    union =
      purchases_total_query(as_of)
      |> union_all(^payments_total_query(as_of))
      |> union_all(^adjustments_total_query(as_of))

    from(u in subquery(union),
      group_by: u.staff_sid,
      having: sum(u.amount * u.direction) != 0,
      select: {u.staff_sid, sum(u.amount * u.direction)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Returns one staff member's history by collection, newest first.

  Each entry holds that collection's purchases on posted scans, the payments
  and adjustments dated after the previous collection up to its own date, and
  the closing balance from `balance/2`. Records after the latest collection
  come first, with `collected_on` nil. Collections with none of this staff
  member's records are left out. Excluded pages never count, as in
  `balances/1`.
  """
  @spec staff_history(Staff.t() | String.t()) :: [CollectionHistory.t()]
  def staff_history(staff_or_sid) do
    sid = sid_of(staff_or_sid)
    dates = list_collections() |> Enum.map(& &1.collected_on) |> Enum.sort(Date)

    purchases =
      counted_purchases_query()
      |> where([pu, r], r.staff_sid == ^sid)
      |> order_by([pu, r, p, s], [s.collected_on, s.id, p.number, r.number, pu.number])
      |> preload([_pu, r, p, s], row: {r, page: {p, scan: s}})
      |> Repo.all()

    payments =
      counted_payments_query()
      |> where([pay], pay.staff_sid == ^sid)
      |> order_by([pay], [pay.received_on, pay.id])
      |> Repo.all()

    adjustments =
      Repo.all(from(a in Adjustment, where: a.staff_sid == ^sid, order_by: [a.entry_date, a.id]))

    purchases = Enum.group_by(purchases, & &1.row.page.scan.collected_on)
    payments = Enum.group_by(payments, &closing_collection(dates, &1.received_on))
    adjustments = Enum.group_by(adjustments, &closing_collection(dates, &1.entry_date))

    (dates ++ [nil])
    |> Enum.reverse()
    |> Enum.map(fn collected_on ->
      %CollectionHistory{
        collected_on: collected_on,
        purchases: Map.get(purchases, collected_on, []),
        payments: Map.get(payments, collected_on, []),
        adjustments: Map.get(adjustments, collected_on, []),
        closing_balance: Decimal.new("0.00")
      }
    end)
    |> Enum.reject(&(&1.purchases == [] and &1.payments == [] and &1.adjustments == []))
    |> Enum.map(&%{&1 | closing_balance: balance(sid, &1.collected_on)})
  end

  # The first collection on or after `date` closes it; nil when none has yet.
  defp closing_collection(dates, date),
    do: Enum.find(dates, &(Date.compare(&1, date) != :lt))

  @doc """
  Records a payment an admin received by hand.

  `attrs` holds `:staff_sid`, `:amount`, `:method` (`"cash"` or
  `"bank_transfer"`) and optional `:received_on`, which defaults to today. The
  recording admin is taken from `:audit_context`; a system actor is the
  fallback.

  A payment created by confirming a payment claim also carries
  `:payment_claim_id`. That link is the only case where a zero amount is
  allowed, because a claim may be made at a zero balance.

  An unknown staff member, a method outside the two, or an amount that is not
  greater than zero (without a claim link) returns a changeset error and
  writes nothing.
  """
  @spec record_payment(map(), keyword()) :: {:ok, Payment.t()} | {:error, Ecto.Changeset.t()}
  def record_payment(attrs, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())
    payment_claim_id = attr(attrs, :payment_claim_id)

    with {:ok, staff} <- fetch_staff(attr(attrs, :staff_sid)),
         {:ok, amount} <- payment_amount(attr(attrs, :amount), payment_claim_id),
         {:ok, method} <- payment_method(attr(attrs, :method)),
         {:ok, received_on} <- date_or_today(attr(attrs, :received_on), Payment, :received_on) do
      Repo.transaction(fn ->
        payment =
          %Payment{}
          |> Payment.changeset(%{
            staff_sid: staff.sid,
            amount: amount,
            method: method,
            received_on: received_on,
            recorded_by_id: actor_id(audit_context),
            payment_claim_id: payment_claim_id
          })
          |> Repo.insert!()

        Audit.log!(audit_context, "app.payment_recorded", %{
          payment_id: payment.id,
          payment_claim_id: payment.payment_claim_id,
          staff_sid: payment.staff_sid,
          amount: Decimal.to_string(payment.amount),
          method: payment.method,
          received_on: Date.to_iso8601(payment.received_on)
        })

        payment
      end)
    end
  end

  @doc """
  Records an adjustment to a staff member's balance.

  `amount` is signed: positive adds what the staff member owes, negative takes
  away. `reason` is trimmed and required. `:entry_date` defaults to today. The
  entering admin is taken from `:audit_context`.
  """
  @spec record_adjustment(map(), keyword()) ::
          {:ok, Adjustment.t()} | {:error, Ecto.Changeset.t()}
  def record_adjustment(attrs, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())

    with {:ok, staff} <- fetch_staff(attr(attrs, :staff_sid)),
         {:ok, amount} <- signed_amount(attr(attrs, :amount)),
         {:ok, reason} <- present_reason(attr(attrs, :reason)),
         {:ok, entry_date} <- date_or_today(attr(attrs, :entry_date), Adjustment, :entry_date) do
      Repo.transaction(fn ->
        adjustment =
          %Adjustment{}
          |> Adjustment.changeset(%{
            staff_sid: staff.sid,
            amount: amount,
            reason: reason,
            entry_date: entry_date,
            entered_by_id: actor_id(audit_context)
          })
          |> Repo.insert!()

        Audit.log!(audit_context, "app.adjustment_recorded", %{
          adjustment_id: adjustment.id,
          staff_sid: adjustment.staff_sid,
          amount: Decimal.to_string(adjustment.amount),
          reason: adjustment.reason,
          entry_date: Date.to_iso8601(adjustment.entry_date)
        })

        adjustment
      end)
    end
  end

  @doc """
  Records a count of the cash box.

  A cash count changes no balance and links to no scan. `:counted_on` defaults
  to today. The counting admin is taken from `:audit_context`.
  """
  @spec record_cash_count(map(), keyword()) :: {:ok, CashCount.t()} | {:error, Ecto.Changeset.t()}
  def record_cash_count(attrs, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())

    with {:ok, amount} <- non_negative_amount(attr(attrs, :amount)),
         {:ok, counted_on} <- date_or_today(attr(attrs, :counted_on), CashCount, :counted_on) do
      Repo.transaction(fn ->
        cash_count =
          %CashCount{}
          |> CashCount.changeset(%{
            amount: amount,
            counted_on: counted_on,
            counted_by_id: actor_id(audit_context)
          })
          |> Repo.insert!()

        Audit.log!(audit_context, "app.cash_count_recorded", %{
          cash_count_id: cash_count.id,
          amount: Decimal.to_string(cash_count.amount),
          counted_on: Date.to_iso8601(cash_count.counted_on)
        })

        cash_count
      end)
    end
  end

  @doc """
  Returns true when a scan is posted or has expired after posting.

  A posted scan is read-only except for corrections and page exclusions.
  """
  @spec posted?(Scan.t()) :: boolean()
  def posted?(%Scan{status: status}), do: status in @posted_statuses

  @doc """
  Corrects the amount of a purchase on a posted scan.

  This is the only edit path after Post. `reason` is trimmed and required. The
  purchase keeps its read amount; only `amount` changes, and the audit log
  keeps the old value, the new value, the reason and the admin.

  A scan that is not posted returns `{:error, :not_posted}`; a purchase that
  does not belong to the scan returns `{:error, :not_found}`.
  """
  @spec correct_purchase(Scan.t(), Purchase.t(), amount(), String.t(), keyword()) ::
          {:ok, Purchase.t()} | {:error, :not_posted | :not_found | Ecto.Changeset.t()}
  def correct_purchase(%Scan{} = scan, %Purchase{} = purchase, amount, reason, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())

    scan_transaction(scan, fn scan ->
      with :ok <- posted(scan),
           {:ok, purchase, _page} <- fetch_box(scan, purchase),
           {:ok, purchase} <- with_posted_amount(purchase),
           {:ok, amount} <- parse_amount(amount),
           {:ok, reason} <- present_reason(reason) do
        corrected =
          purchase
          |> Purchase.changeset(%{amount: amount, review_state: "saved"})
          |> Repo.update!()

        Audit.log!(audit_context, "app.purchase_corrected", %{
          purchase_id: corrected.id,
          scan_id: scan.id,
          old_amount: Decimal.to_string(purchase.amount),
          new_amount: Decimal.to_string(corrected.amount),
          reason: reason
        })

        {:ok, corrected}
      end
    end)
  end

  @doc """
  Corrects the amount of a cash payment created from a posted scan.

  A posted scan is read-only except for corrections. The payment keeps its
  staff member, method and `received_on`; only `amount` changes, and the audit
  log keeps the old value, the new value, the reason and the admin.

  A scan that is not posted returns `{:error, :not_posted}`. A payment that
  does not belong to a row of this scan returns `{:error, :not_found}`.
  """
  @spec correct_payment(Scan.t(), Payment.t(), amount(), String.t(), keyword()) ::
          {:ok, Payment.t()} | {:error, :not_posted | :not_found | Ecto.Changeset.t()}
  def correct_payment(%Scan{} = scan, %Payment{} = payment, amount, reason, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())

    scan_transaction(scan, fn scan ->
      with :ok <- posted(scan),
           {:ok, payment, _page} <- fetch_scan_payment(scan, payment),
           {:ok, amount} <- non_negative_payment_amount(amount),
           {:ok, reason} <- present_reason(reason) do
        corrected =
          payment
          |> Payment.changeset(%{amount: amount})
          |> Repo.update!()

        update_cash_paid_box!(payment, corrected.amount)

        Audit.log!(audit_context, "app.payment_corrected", %{
          payment_id: corrected.id,
          scan_id: scan.id,
          staff_sid: corrected.staff_sid,
          old_amount: Decimal.to_string(payment.amount),
          new_amount: Decimal.to_string(corrected.amount),
          reason: reason
        })

        {:ok, corrected}
      end
    end)
  end

  @doc """
  Lists the cash payments created from a posted scan, by page and row.
  """
  @spec payments_for_scan(Scan.t()) :: [Payment.t()]
  def payments_for_scan(%Scan{id: scan_id}) do
    Repo.all(
      from pay in Payment,
        join: r in Row,
        on: r.id == pay.row_id,
        join: p in Page,
        on: p.id == r.page_id,
        where: p.scan_id == ^scan_id,
        order_by: [asc: p.number, asc: r.number, asc: pay.id],
        preload: [:staff, row: [:page, :staff]]
    )
  end

  @doc """
  Lists payments, newest received date first, with staff and recorder loaded.
  """
  @spec list_payments() :: [Payment.t()]
  def list_payments do
    Repo.all(
      from p in Payment,
        order_by: [desc: p.received_on, desc: p.id],
        preload: [:staff, :recorded_by]
    )
  end

  @doc """
  Lists adjustments, newest entry date first, with staff and entrant loaded.
  """
  @spec list_adjustments() :: [Adjustment.t()]
  def list_adjustments do
    Repo.all(
      from a in Adjustment,
        order_by: [desc: a.entry_date, desc: a.id],
        preload: [:staff, :entered_by]
    )
  end

  @doc """
  Lists cash counts, newest count date first, with the counter loaded.
  """
  @spec list_cash_counts() :: [CashCount.t()]
  def list_cash_counts do
    Repo.all(
      from c in CashCount,
        order_by: [desc: c.counted_on, desc: c.id],
        preload: [:counted_by]
    )
  end

  @doc """
  Lists the price box reads of `scan`, in page, row and box order.

  Each purchase has its row, the row's page and the row's staff member loaded.
  """
  @spec list_purchases(Scan.t()) :: [Purchase.t()]
  def list_purchases(%Scan{} = scan) do
    from(pu in Purchase,
      join: r in Row,
      on: r.id == pu.row_id,
      join: p in Page,
      on: p.id == r.page_id,
      where: p.scan_id == ^scan.id,
      order_by: [p.number, r.number, pu.number],
      preload: [row: [:page, :staff]]
    )
    |> Repo.all()
  end

  @doc """
  Returns every collection, newest first, with its scans.

  Scans with the same `collected_on` form one collection. Collections are
  derived, never stored.
  """
  @spec list_collections() :: [Collection.t()]
  def list_collections do
    scans =
      Repo.all(
        from s in Scan,
          where: s.status in ^@readable_statuses,
          order_by: [desc: s.collected_on, desc: s.uploaded_at, desc: s.id]
      )

    scans_by_date = Enum.group_by(scans, & &1.collected_on)
    dates = scans_by_date |> Map.keys() |> Enum.sort({:desc, Date})

    Enum.map(dates, fn date ->
      %Collection{
        collected_on: date,
        scans: Map.get(scans_by_date, date, [])
      }
    end)
  end

  @doc """
  Returns the period that ends on `collected_on`.

  The period starts at the previous distinct collection date, inclusive, or is
  open at the start for the first collection.
  """
  @spec period_for(Date.t()) :: Period.t()
  def period_for(%Date{} = collected_on) do
    previous =
      Repo.one(
        from s in Scan,
          where: s.status in ^@readable_statuses and s.collected_on < ^collected_on,
          select: max(s.collected_on)
      )

    %Period{from: previous, through: collected_on}
  end

  ## Review reads

  @typedoc """
  One page of a scan as the review screen draws it: the page, and each row
  with its staff member and its boxes, price boxes first, in box order.
  """
  @type review_page :: %{page: Page.t(), rows: [%{row: Row.t(), boxes: [box()]}]}

  @typedoc """
  What Post will change, or did change once the scan is posted. Excluded pages
  are listed and count nothing.
  """
  @type will_post :: %{
          purchases: non_neg_integer(),
          purchase_total: Decimal.t(),
          cash_payments: non_neg_integer(),
          cash_total: Decimal.t(),
          staff: non_neg_integer(),
          excluded_pages: [Page.t()]
        }

  @typedoc "A possible owner of a row: a staff member or a Directory entry."
  @type owner :: %{
          source: :staff | :directory,
          sid: String.t(),
          name: String.t(),
          hits: non_neg_integer() | nil,
          staff: Staff.t() | nil,
          entry: Entry.t() | nil
        }

  @doc """
  Returns every page of `scan` with its rows and boxes, in page and row order.

  Excluded pages and rows with no boxes are included, so the review screen can
  show them as such.
  """
  @spec list_review_pages(Scan.t()) :: [review_page()]
  def list_review_pages(%Scan{} = scan) do
    pages = Repo.all(from p in Page, where: p.scan_id == ^scan.id, order_by: p.number)
    page_ids = Enum.map(pages, & &1.id)

    rows =
      Repo.all(from r in Row, where: r.page_id in ^page_ids, order_by: r.number, preload: :staff)

    row_ids = Enum.map(rows, & &1.id)

    boxes_by_row =
      (Enum.sort_by(boxes_for(Purchase, row_ids), & &1.number) ++
         Enum.sort_by(boxes_for(CashPaidBoxRead, row_ids), & &1.number))
      |> Enum.group_by(& &1.row_id)

    rows_by_page = Enum.group_by(rows, & &1.page_id)

    Enum.map(pages, fn page ->
      rows =
        rows_by_page
        |> Map.get(page.id, [])
        |> Enum.map(&%{row: &1, boxes: Map.get(boxes_by_row, &1.id, [])})

      %{page: page, rows: rows}
    end)
  end

  @doc """
  Summarises what Post will change for `scan`: purchase and cash payment counts
  and totals, how many staff balances change, and the excluded pages.

  It applies the rules `post_scan/2` applies: an open box posts its read
  amount, a confirmed or saved box its amount, an empty or unreadable box
  nothing. For a posted scan it is what Post changed, with cash taken from the
  scan's payments so a payment correction shows in the summary.
  """
  @spec will_post(Scan.t()) :: will_post()
  def will_post(%Scan{} = scan) do
    {excluded, active} =
      scan |> list_review_pages() |> Enum.split_with(&(&1.page.excluded_at != nil))

    posting =
      for %{rows: rows} <- active,
          %{row: row, boxes: boxes} <- rows,
          box <- boxes,
          amount = posting_amount(box),
          amount != nil,
          do: {row, box, amount}

    {purchases, cash} = Enum.split_with(posting, fn {_, box, _} -> match?(%Purchase{}, box) end)
    cash = if posted?(scan), do: scan_cash_items(scan), else: cash

    %{
      purchases: length(purchases),
      purchase_total: sum_amounts(purchases),
      cash_payments: length(cash),
      cash_total: sum_amounts(cash),
      staff: count_changed_balances(purchases ++ cash),
      excluded_pages: Enum.map(excluded, & &1.page)
    }
  end

  # A staff member who paid in cash for everything they bought keeps the same
  # balance. Rows without a staff member yet count as one person each.
  defp count_changed_balances(posting) do
    posting
    |> Enum.group_by(fn {row, _box, _amount} -> row.staff_sid || row.id end, &balance_change/1)
    |> Enum.count(fn {_owner, changes} ->
      not Decimal.equal?(Enum.reduce(changes, &Decimal.add/2), 0)
    end)
  end

  defp balance_change({_row, %Purchase{}, amount}), do: amount
  defp balance_change({_row, %CashPaidBoxRead{}, amount}), do: Decimal.negate(amount)
  defp balance_change({_row, %Payment{}, amount}), do: Decimal.negate(amount)

  # A posted scan's cash summary follows its Payment rows, which corrections
  # edit directly. A legacy payment links to no box, so reading box amounts
  # would keep showing the original figure.
  defp scan_cash_items(%Scan{id: scan_id}) do
    from(pay in Payment,
      join: r in Row,
      on: r.id == pay.row_id,
      join: p in Page,
      on: p.id == r.page_id,
      where: p.scan_id == ^scan_id and is_nil(p.excluded_at),
      select: {r, pay, pay.amount}
    )
    |> Repo.all()
  end

  @doc """
  Saves a typed amount into a box that was read as empty, so it posts.

  The reader writes no record for an empty box, so this writes one, decided as
  saved. `kind` is `:price_box` or `:cash_paid_box`.
  """
  @spec add_box_amount(Scan.t(), Row.t(), :price_box | :cash_paid_box, pos_integer(), amount()) ::
          {:ok, box()} | {:error, decision_error()}
  def add_box_amount(%Scan{} = scan, %Row{} = row, kind, number, amount)
      when kind in [:price_box, :cash_paid_box] do
    schema = box_schema(to_string(kind))

    scan_transaction(scan, fn scan ->
      with {:ok, row, page} <- fetch_row(scan, row),
           :ok <- editable(scan, page),
           {:ok, amount} <- parse_amount(amount) do
        schema
        |> struct()
        |> schema.changeset(%{
          row_id: row.id,
          number: number,
          review_state: "saved",
          amount: amount
        })
        |> Repo.insert()
      end
    end)
  end

  @doc """
  Finds staff and Directory entries who may own a row, for a typed name or sid.

  A seven-character sid with `?` for unread positions is ranked by matching
  positions and keeps candidates with at least four. Anything else matches part
  of a name or sid, or a staff sid the reader confuses with the typed one. A
  staff member hides the Directory entry with the same sid.

  When the Directory cannot be reached, `:directory_unavailable?` is true and
  the local staff matches are still returned.
  """
  @spec search_row_owners(String.t()) :: %{
          owners: [owner()],
          directory_unavailable?: boolean()
        }
  def search_row_owners(query) when is_binary(query) do
    query |> String.trim() |> String.upcase() |> do_search_row_owners()
  end

  @doc """
  Returns only the candidates from `search_row_owners/1`.
  """
  @spec find_row_owners(String.t()) :: [owner()]
  def find_row_owners(query) when is_binary(query), do: search_row_owners(query).owners

  defp do_search_row_owners("") do
    %{owners: [], directory_unavailable?: false}
  end

  defp do_search_row_owners(query) do
    if String.length(query) == 7 and String.contains?(query, "?") do
      # ponytail: the Directory matches substrings only, so a misread sid is
      # searched by its prefix before the first "?". Upgrade path: a Directory
      # filter per known position.
      prefix = query |> String.split("?") |> hd()
      directory_query = if String.length(prefix) >= 3, do: prefix
      {pool, directory_unavailable?} = owner_pool(directory_query)

      owners =
        pool
        |> Enum.map(&%{&1 | hits: position_hits(query, &1.sid)})
        |> Enum.filter(&(&1.hits >= 4))
        |> Enum.sort_by(&(-&1.hits))
        |> Enum.take(5)

      %{owners: owners, directory_unavailable?: directory_unavailable?}
    else
      look_alikes = if complete_sid?(query), do: look_alike_sids(query), else: []
      {pool, directory_unavailable?} = owner_pool(query, look_alikes)

      owners =
        pool
        |> Enum.filter(
          &(String.contains?(&1.sid, query) or String.contains?(String.upcase(&1.name), query) or
              &1.sid in look_alikes)
        )
        |> Enum.sort_by(&(&1.sid != query))
        |> Enum.take(5)

      %{owners: owners, directory_unavailable?: directory_unavailable?}
    end
  end

  defp owner_pool(directory_query, look_alikes \\ []) do
    staff =
      for s <- Accounts.list_staff(), is_nil(s.deactivated_at) do
        %{
          source: :staff,
          sid: s.sid,
          name: "#{s.first_name} #{s.last_name}",
          hits: nil,
          staff: s,
          entry: nil
        }
      end

    known = MapSet.new(staff, & &1.sid)

    {entries, directory_unavailable?} =
      case directory_query && Directory.search(directory_query) do
        {:ok, entries} -> {entries ++ directory_entries(look_alikes), false}
        {:error, _reason} -> {[], true}
        nil -> {[], false}
      end

    directory =
      for e <- entries, sid = Staff.normalize_sid(e.sid), not MapSet.member?(known, sid) do
        %{
          source: :directory,
          sid: sid,
          name: "#{e.first_name} #{e.last_name}",
          hits: nil,
          staff: nil,
          entry: e
        }
      end

    {staff ++ directory, directory_unavailable?}
  end

  defp directory_entries(sids) do
    for sid <- sids, {:ok, entry} <- [Directory.lookup(sid)], do: entry
  end

  defp position_hits(query, sid) do
    query
    |> String.graphemes()
    |> Enum.zip(String.graphemes(sid))
    |> Enum.count(fn {a, b} -> a == b end)
  end

  # What a box posts. `confirm_open_boxes!/1` makes an open box post its read
  # amount at Post, which is why an open box counts here.
  defp posting_amount(%{review_state: "open", read_amount: read}), do: read

  defp posting_amount(%{review_state: state, amount: amount})
       when state in @posting_review_states,
       do: amount

  defp posting_amount(_box), do: nil

  defp sum_amounts(items) do
    Enum.reduce(items, Decimal.new("0.00"), fn {_, _, amount}, acc -> Decimal.add(acc, amount) end)
  end

  ## Ingest

  defp insert_row!(page, read) do
    attrs = %{
      page_id: page.id,
      number: read["number"],
      kind: read["kind"],
      sid: read["sid"],
      sid_source: read["sid_source"],
      cells: read["cells"] || []
    }

    case Repo.insert(Row.changeset(%Row{}, attrs)) do
      {:ok, row} -> row
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp insert_boxes!(row, boxes) do
    Enum.reduce(boxes, false, fn box, filled? ->
      case ingest_box_amount(box) do
        :empty -> filled?
        {:ok, read_amount} -> insert_box!(row, box, read_amount, "open")
        :unreadable -> insert_box!(row, box, nil, "unreadable")
      end
    end)
  end

  defp insert_box!(row, box, read_amount, review_state) do
    schema = box_schema(box["kind"])

    attrs = %{
      row_id: row.id,
      number: box["number"],
      read_amount: read_amount,
      characters: box["characters"] || [],
      score: box["score"],
      cuts: box["cuts"] || [],
      review_state: review_state
    }

    case Repo.insert(schema.changeset(struct(schema), attrs)) do
      {:ok, _box} -> true
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  # A box with no ink carries no record. A box with ink whose characters the
  # reader could not turn into a storable amount stays open as unreadable, so
  # the admin can see its crop and decide it. The reader crops a box only when
  # it holds ink, so an amount and a crop both missing mean an empty box.
  defp ingest_box_amount(box) do
    case box["amount"] do
      nil ->
        if inked?(box), do: :unreadable, else: :empty

      amount ->
        case read_amount(amount) do
          {:ok, decimal} -> {:ok, decimal}
          :error -> :unreadable
        end
    end
  end

  defp inked?(box),
    do: not is_nil(box["crop_key"]) or (box["characters"] || []) != []

  defp read_amount(%Decimal{} = amount) do
    case valid_amount(amount) do
      {:ok, amount} -> if Decimal.negative?(amount), do: :error, else: {:ok, amount}
      {:error, _message} -> :error
    end
  end

  defp read_amount(amount) when is_binary(amount) do
    case Decimal.parse(String.trim(amount)) do
      {decimal, ""} -> read_amount(decimal)
      _ -> :error
    end
  end

  defp read_amount(_amount), do: :error

  defp box_schema("cash_paid_box"), do: CashPaidBoxRead
  defp box_schema("price_box"), do: Purchase

  defp auto_match_row(_row, _read, false, _threshold, _directory), do: :ok

  defp auto_match_row(%Row{kind: "printed"} = row, _read, true, _threshold, _directory) do
    if complete_sid?(row.sid) do
      case Repo.get(Staff, row.sid) do
        %Staff{} = staff -> update_row(row, %{staff_sid: staff.sid})
        nil -> :ok
      end
    else
      :ok
    end
  end

  defp auto_match_row(%Row{kind: "blank"} = row, read, true, threshold, directory) do
    if confident_cells?(read["cells"] || [], threshold) and complete_sid?(row.sid) and
         no_look_alike?(row.sid, directory) do
      case Repo.get(Staff, row.sid) do
        %Staff{} = staff -> update_row(row, %{staff_sid: staff.sid})
        nil -> auto_match_from_directory(row, directory)
      end
    else
      :ok
    end
  end

  # A sid missing from the resolved Directory results was not looked up after
  # an earlier failure, which does not prove the other sid is unused. Only
  # `:not_found` clears a look-alike.
  defp no_look_alike?(sid, directory) do
    look_alikes = look_alike_sids(sid)

    not Repo.exists?(from(s in Staff, where: s.sid in ^look_alikes)) and
      Enum.all?(look_alikes, &(Map.get(directory, &1) == {:error, :not_found}))
  end

  defp lookup_read_directory(read, threshold, results) do
    if directory_read?(read, threshold) do
      lookup_row_directory(read["sid"], results)
    else
      {:ok, results}
    end
  end

  defp directory_read?(read, threshold) do
    read["kind"] == "blank" and read_filled?(read) and complete_sid?(read["sid"]) and
      confident_cells?(read["cells"] || [], threshold)
  end

  defp read_filled?(read) do
    Enum.any?(read["boxes"] || [], fn box -> ingest_box_amount(box) != :empty end)
  end

  defp lookup_row_directory(sid, results) do
    look_alikes = look_alike_sids(sid)

    if Repo.exists?(from(s in Staff, where: s.sid in ^look_alikes)) do
      {:ok, results}
    else
      resolve_look_alikes(sid, look_alikes, results)
    end
  end

  defp resolve_look_alikes(sid, look_alikes, results) do
    case lookup_look_alikes(look_alikes, results) do
      {:ok, results} -> lookup_row_sid(sid, results)
      {:found, results} -> {:ok, results}
      {:error, results} -> {:error, results}
    end
  end

  # A look-alike in the Directory leaves the row for review, so the row's own
  # sid needs no lookup.
  defp lookup_look_alikes(look_alikes, results) do
    Enum.reduce_while(look_alikes, {:ok, results}, fn sid, {:ok, results} ->
      case lookup_sid(sid, results) do
        {:ok, {:ok, _entry}, results} -> {:halt, {:found, results}}
        {:ok, {:error, :not_found}, results} -> {:cont, {:ok, results}}
        {:error, results} -> {:halt, {:error, results}}
      end
    end)
  end

  defp lookup_row_sid(sid, results) do
    case Repo.get(Staff, sid) do
      %Staff{} -> {:ok, results}
      nil -> lookup_row_self(sid, results)
    end
  end

  defp lookup_row_self(sid, results) do
    case lookup_sid(sid, results) do
      {:ok, _result, results} -> {:ok, results}
      {:error, results} -> {:error, results}
    end
  end

  # Each distinct sid is looked up once for the scan, and the first failure
  # other than `:not_found` stops every later lookup for the scan.
  defp lookup_sid(sid, results) do
    case Map.fetch(results, sid) do
      {:ok, result} ->
        {:ok, result, results}

      :error ->
        case Directory.lookup(sid) do
          {:error, reason} = result when reason != :not_found ->
            {:error, Map.put(results, sid, result)}

          result ->
            {:ok, result, Map.put(results, sid, result)}
        end
    end
  end

  # The line reader confidently reads a handwritten V as U, B as 6 and Z as 2.
  # Returns every other sid that such misreads would have turned into `sid`.
  # The count doubles with each such character, so call it only on a complete sid.
  defp look_alike_sids(sid) do
    sid
    |> String.graphemes()
    |> Enum.reduce([""], fn char, sids ->
      for start <- sids, written <- written_as(char), do: start <> written
    end)
    |> List.delete(sid)
  end

  defp written_as("U"), do: ["U", "V"]
  defp written_as("6"), do: ["6", "B"]
  defp written_as("2"), do: ["2", "Z"]
  defp written_as(char), do: [char]

  defp auto_match_from_directory(row, directory) do
    with {:ok, {:ok, entry}} <- Map.fetch(directory, row.sid),
         {:ok, staff} <- import_entry(entry) do
      update_row(row, %{staff_sid: staff.sid})
    else
      _ -> :ok
    end
  end

  defp import_entry(%Entry{} = entry) do
    sid = Staff.normalize_sid(entry.sid)

    case Accounts.import_directory_staff([entry]) do
      %{imported: [staff | _]} ->
        {:ok, staff}

      %{linked: [staff | _]} ->
        {:ok, staff}

      %{skipped: [_sid | _]} ->
        case Repo.get(Staff, sid) do
          %Staff{} = staff -> {:ok, staff}
          nil -> {:error, %Ecto.Changeset{data: %Staff{sid: sid}, params: %{}}}
        end

      %{errors: [{_sid, changeset} | _]} ->
        {:error, changeset}
    end
  end

  defp staff_attrs(row, attrs) do
    %{
      sid: Map.get(attrs, :sid) || Map.get(attrs, "sid") || row.sid,
      first_name: Map.get(attrs, :first_name) || Map.get(attrs, "first_name"),
      last_name: Map.get(attrs, :last_name) || Map.get(attrs, "last_name"),
      email: Map.get(attrs, :email) || Map.get(attrs, "email"),
      not_in_directory: true
    }
  end

  ## Flags

  defp box_flags(%{review_state: state} = box, rows, pages, threshold)
       when state in @open_review_states do
    row = Map.fetch!(rows, box.row_id)
    page = Map.fetch!(pages, row.page_id)
    low? = state == "unreadable" or low_score?(box.characters, threshold)
    cut? = box.cuts != []

    low_flags =
      if low? do
        key = {1, box.score, page.number, row.number, box.number}

        [
          {key,
           %Flag{
             kind: :low_score_amount,
             score: box.score,
             page: page,
             row: row,
             box: box,
             read_value: box.read_amount
           }}
        ]
      else
        []
      end

    cut_flags =
      if cut? do
        key = {2, box.score, page.number, row.number, box.number}

        [
          {key,
           %Flag{
             kind: :cut_split_box,
             score: box.score,
             page: page,
             row: row,
             box: box,
             read_value: box.read_amount
           }}
        ]
      else
        []
      end

    low_flags ++ cut_flags
  end

  defp box_flags(_box, _rows, _pages, _threshold), do: []

  defp sid_flag(row, page) do
    score = lowest_cell_score(row.cells)

    {{3, score, page.number, row.number, 0},
     %Flag{
       kind: :handwritten_sid,
       score: score,
       page: page,
       row: row,
       read_value: row.sid
     }}
  end

  defp duplicate_flags(scan, active_ids) do
    from(d in DuplicateFlag,
      join: page in Page,
      on: page.id == d.page_id,
      join: matching in Page,
      on: matching.id == d.matching_page_id,
      where: page.scan_id == ^scan.id,
      where: is_nil(d.decision),
      where: page.id in ^active_ids and is_nil(matching.excluded_at),
      select: {d, page}
    )
    |> Repo.all()
    |> Enum.map(fn {duplicate, page} ->
      key = {4, -duplicate.match_share, page.number, 0, 0}

      {key,
       %Flag{
         kind: :duplicate_page,
         score: duplicate.match_share * 1.0,
         page: page,
         duplicate: duplicate
       }}
    end)
  end

  defp low_score?(characters, threshold) do
    Enum.any?(characters, fn character ->
      case character["score"] do
        score when is_number(score) -> score < threshold
        _ -> false
      end
    end)
  end

  defp lowest_cell_score(cells) do
    cells
    |> Enum.map(& &1["score"])
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      scores -> Enum.min(scores)
    end
  end

  ## Duplicate detection

  defp detect_duplicates(scan, scope) do
    case Repo.transaction(fn -> run_duplicate_detection(scan, scope) end) do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp run_duplicate_detection(scan, scope) do
    current_pages =
      Repo.all(
        from p in Page,
          where: p.scan_id == ^scan.id and is_nil(p.excluded_at),
          order_by: p.number
      )

    candidates = duplicate_candidates(scope)
    settings = Settings.get()
    minimum = settings.duplicate_min_filled_boxes
    required_share = settings.duplicate_match_share

    Enum.each(current_pages, fn page ->
      detect_page_duplicates(scan, page, candidates, minimum, required_share)
    end)
  end

  defp detect_page_duplicates(scan, page, candidates, minimum, required_share) do
    current = fingerprint(page.id, :read)

    Enum.each(candidates, fn candidate ->
      detect_candidate_duplicate(scan, page, candidate, current, minimum, required_share)
    end)
  end

  # An inclusion checks the page against every readable page, whichever one
  # came first. Recorded flags are read before the current share, preferring
  # the flag whose page is the one being included, so a decision on this page
  # stands or reopens and a decision on the other page cannot hide it. On a
  # posted scan the flag must sit on this page for the inclusion gate to see
  # it; on a scan in review it must be listed in this scan's flags.
  defp detect_page_against_all(scan, page) do
    settings = Settings.get()
    candidates = duplicate_candidates(:all)
    current = fingerprint(page.id, include_fingerprint_mode(scan.status))

    Enum.each(candidates, fn candidate ->
      other = candidate.page

      if other.id != page.id do
        earlier = fingerprint(other.id, fingerprint_mode(candidate.scan_status))
        ask_about_matching_pair(scan, page, other, earlier, current, settings)
      end
    end)
  end

  defp ask_about_matching_pair(scan, page, other, earlier, current, settings) do
    minimum = settings.duplicate_min_filled_boxes
    required = settings.duplicate_match_share
    flags = duplicate_pair_flags(page, other)
    own = Enum.find(flags, &(&1.page_id == page.id))
    reverse = Enum.find(flags, &(&1.page_id == other.id))
    share = pair_match_share(earlier, current, minimum, required)

    case own do
      %DuplicateFlag{decision: "exclude"} = flag -> reopen_duplicate_flag(flag)
      %DuplicateFlag{} -> :ok
      nil -> ask_without_own_flag(scan, page, other, reverse, share)
    end
  end

  defp duplicate_pair_flags(page, other) do
    Repo.all(
      from d in DuplicateFlag,
        where:
          (d.page_id == ^page.id and d.matching_page_id == ^other.id) or
            (d.page_id == ^other.id and d.matching_page_id == ^page.id)
    )
  end

  defp ask_without_own_flag(_scan, _page, _other, nil, nil), do: :ok

  defp ask_without_own_flag(_scan, page, other, nil, share),
    do: insert_duplicate_flag(page, other, share)

  defp ask_without_own_flag(_scan, _page, _other, %DuplicateFlag{decision: "keep"}, _share),
    do: :ok

  defp ask_without_own_flag(%Scan{status: status}, page, other, %DuplicateFlag{} = reverse, share)
       when status in @posted_statuses do
    move_question_to_page(page, other, reverse, share)
  end

  defp ask_without_own_flag(
         _scan,
         %Page{scan_id: page_scan_id} = page,
         %Page{scan_id: other_scan_id} = other,
         %DuplicateFlag{} = reverse,
         share
       )
       when other_scan_id != page_scan_id do
    move_question_to_page(page, other, reverse, share)
  end

  defp ask_without_own_flag(
         _scan,
         _page,
         _other,
         %DuplicateFlag{decision: "exclude"} = reverse,
         _share
       ),
       do: reopen_duplicate_flag(reverse)

  defp ask_without_own_flag(_scan, _page, _other, %DuplicateFlag{}, _share), do: :ok

  defp move_question_to_page(page, other, reverse, share) do
    delete_open_flag(reverse)
    insert_duplicate_flag(page, other, share || reverse.match_share)
  end

  # Only an admin may record Keep, so an open question that moves is deleted. A
  # Keep written here would let the other page be included later unasked.
  defp delete_open_flag(%DuplicateFlag{decision: nil} = flag), do: Repo.delete!(flag)
  defp delete_open_flag(%DuplicateFlag{}), do: :ok

  defp reopen_duplicate_flag(%DuplicateFlag{id: id}) do
    Repo.update_all(
      from(d in DuplicateFlag, where: d.id == ^id),
      set: [decision: nil, updated_at: now()]
    )

    :ok
  end

  # An excluded page of a posted scan can hold open boxes, which count at their
  # read amount once the page is included.
  defp include_fingerprint_mode(status) when status in @posted_statuses, do: :posting
  defp include_fingerprint_mode(_status), do: :read

  defp detect_candidate_duplicate(scan, page, candidate, current, minimum, required_share) do
    other = candidate.page

    if comparable?(scan, page, other) do
      earlier = fingerprint(other.id, fingerprint_mode(candidate.scan_status))

      case duplicate_match_share(earlier, current, minimum, required_share) do
        nil -> :ok
        share -> insert_duplicate_flag(page, other, share)
      end
    end
  end

  defp duplicate_match_share(earlier, current, minimum, required_share) do
    case match_share_at_least(earlier, current, minimum) do
      share when is_integer(share) and share >= required_share -> share
      _ -> nil
    end
  end

  # An inclusion takes the higher of the two directions, so a shorter page
  # whose boxes all appear on a longer one still matches it.
  defp pair_match_share(earlier, current, minimum, required_share) do
    shares = [
      duplicate_match_share(earlier, current, minimum, required_share),
      duplicate_match_share(current, earlier, minimum, required_share)
    ]

    case Enum.reject(shares, &is_nil/1) do
      [] -> nil
      shares -> Enum.max(shares)
    end
  end

  defp match_share_at_least(earlier, current, minimum) do
    if earlier != [] and length(earlier) >= minimum do
      match_share(earlier, current)
    end
  end

  defp duplicate_candidates(:all) do
    from(p in Page,
      join: s in Scan,
      on: s.id == p.scan_id,
      where: s.status in ^@readable_statuses and is_nil(p.excluded_at),
      select: %{page: p, scan_status: s.status}
    )
    |> Repo.all()
  end

  defp duplicate_candidates({:posted_since, uploaded_at}) do
    from(p in Page,
      join: s in Scan,
      on: s.id == p.scan_id,
      where:
        s.status in ^@posted_statuses and s.posted_at >= ^uploaded_at and
          is_nil(p.excluded_at),
      select: %{page: p, scan_status: s.status}
    )
    |> Repo.all()
  end

  defp comparable?(scan, page, other) do
    other.id != page.id and
      (other.scan_id != scan.id or other.number < page.number)
  end

  defp fingerprint_mode(status) when status in @posted_statuses, do: :confirmed
  defp fingerprint_mode(_status), do: :read

  defp fingerprint(page_id, mode) do
    page_id
    |> page_boxes(mode)
    |> Enum.map(fn box -> {box.sid, box.kind, box.number, box.amount} end)
  end

  # The page's filled boxes with the row they sit on. Duplicate detection and
  # the compare view read this one list, so the share and the marks cannot
  # disagree about which boxes count.
  defp page_boxes(page_id, mode) do
    rows = Repo.all(from r in Row, where: r.page_id == ^page_id, order_by: [r.number, r.id])
    rows_by_id = Map.new(rows, &{&1.id, &1})

    (boxes_for(Purchase, Map.keys(rows_by_id)) ++
       boxes_for(CashPaidBoxRead, Map.keys(rows_by_id)))
    |> Enum.flat_map(fn box ->
      row = Map.fetch!(rows_by_id, box.row_id)

      case amount_key(box, mode) do
        nil ->
          []

        amount ->
          [
            %{
              row: row.number,
              sid: row.sid,
              kind: box_kind(box),
              number: box.number,
              amount: amount
            }
          ]
      end
    end)
    |> Enum.sort_by(&{&1.row, &1.kind, &1.number})
  end

  defp box_kind(%Purchase{}), do: :price_box
  defp box_kind(%CashPaidBoxRead{}), do: :cash_paid_box

  defp mark_boxes(earlier, current) do
    {pairs, _left} =
      Enum.map_reduce(earlier, current, fn earlier_box, available ->
        case take_current(available, earlier_box) do
          {mark, nil, available} -> {{mark, earlier_box, nil}, available}
          {mark, current_box, available} -> {{mark, earlier_box, current_box}, available}
        end
      end)

    earlier_marks = Map.new(pairs, fn {mark, earlier_box, _} -> {box_key(earlier_box), mark} end)

    current_marks =
      for {mark, _earlier, %{} = current_box} <- pairs, into: %{} do
        {box_key(current_box), mark}
      end

    matched = Enum.count(pairs, fn {mark, _earlier, _current} -> mark == :match end)
    {earlier_marks, current_marks, matched}
  end

  defp take_current(available, earlier_box) do
    case Enum.find_index(available, &same_box?(&1, earlier_box)) do
      nil ->
        case Enum.find_index(available, &same_position?(&1, earlier_box)) do
          nil ->
            {:missing, nil, available}

          index ->
            {current_box, available} = List.pop_at(available, index)
            {:differs, current_box, available}
        end

      index ->
        {current_box, available} = List.pop_at(available, index)
        {:match, current_box, available}
    end
  end

  defp same_box?(current_box, earlier_box) do
    same_position?(current_box, earlier_box) and current_box.amount == earlier_box.amount
  end

  defp same_position?(current_box, earlier_box) do
    current_box.sid == earlier_box.sid and current_box.kind == earlier_box.kind and
      current_box.number == earlier_box.number
  end

  defp box_key(box), do: {box.row, box.kind, box.number}

  defp scan_status(scan_id) do
    Repo.one!(from s in Scan, where: s.id == ^scan_id, select: s.status)
  end

  defp amount_key(box, :read), do: decimal_key(box.read_amount)

  defp amount_key(box, :confirmed) do
    if box.review_state in @posting_review_states, do: decimal_key(box.amount)
  end

  defp amount_key(%{review_state: state} = box, :posting) when state in @posting_review_states,
    do: decimal_key(box.amount)

  defp amount_key(%{review_state: "open"} = box, :posting), do: decimal_key(box.read_amount)
  defp amount_key(_box, :posting), do: nil

  defp decimal_key(nil), do: nil
  defp decimal_key(%Decimal{} = amount), do: Decimal.to_string(amount, :normal)

  defp match_share(earlier, current) do
    matched =
      current
      |> Enum.frequencies()
      |> then(fn counts -> Enum.reduce(earlier, {0, counts}, &count_match/2) end)
      |> elem(0)

    div(matched * 100, length(earlier))
  end

  defp count_match(item, {matched, counts}) do
    case Map.get(counts, item, 0) do
      0 -> {matched, counts}
      count -> {matched + 1, Map.put(counts, item, count - 1)}
    end
  end

  defp insert_duplicate_flag(page, other, share) do
    unless Repo.get_by(DuplicateFlag, page_id: page.id, matching_page_id: other.id) do
      attrs = %{page_id: page.id, matching_page_id: other.id, match_share: share}

      case Repo.insert(DuplicateFlag.changeset(%DuplicateFlag{}, attrs)) do
        {:ok, _flag} -> :ok
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end
  end

  ## Decisions

  @doc """
  Returns whether the boxes and rows of `page` can still be decided.

  After Post only a page that never counted in a balance can: one excluded
  before Post and not included since. The amounts of every other page change
  only through a correction with a reason.
  """
  @spec page_editable?(Scan.t(), Page.t()) :: boolean()
  def page_editable?(%Scan{} = scan, %Page{} = page), do: editable(scan, page) == :ok

  defp editable(%Scan{status: status}, _page) when status not in @posted_statuses, do: :ok
  defp editable(%Scan{}, %Page{excluded_at: nil}), do: {:error, :posted}

  defp editable(scan, page) do
    if posted_before_exclusion?(scan, page), do: {:error, :posted}, else: :ok
  end

  defp posted_before_exclusion?(%Scan{posted_at: posted_at}, %Page{excluded_at: excluded_at}),
    do: DateTime.after?(excluded_at, posted_at)

  # Including a page can find a new duplicate even when its amounts were posted
  # before, so the decision stays open on every excluded page.
  defp duplicate_decidable(%Scan{status: status}, _page) when status not in @posted_statuses,
    do: :ok

  defp duplicate_decidable(%Scan{}, %Page{excluded_at: nil}), do: {:error, :posted}
  defp duplicate_decidable(%Scan{}, %Page{}), do: :ok

  defp scan_transaction(%Scan{} = scan, fun, opts \\ []) do
    Repo.transaction(fn ->
      if Keyword.get(opts, :serialize_post, false), do: acquire_post_lock!()
      apply_to_locked_scan(scan.id, fun)
    end)
  end

  defp apply_to_locked_scan(scan_id, fun) do
    case lock_scan(scan_id) do
      nil -> Repo.rollback(:not_found)
      locked -> apply_locked_scan(locked, fun)
    end
  end

  defp apply_locked_scan(locked, fun) do
    case fun.(locked) do
      {:ok, value} -> value
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp lock_scan(id), do: Repo.one(from s in Scan, where: s.id == ^id, lock: "FOR UPDATE")

  defp acquire_post_lock! do
    Repo.query!("SELECT pg_advisory_xact_lock($1)", [@post_lock_key])
  end

  defp fetch_box(%Scan{id: scan_id}, %Purchase{id: id}) do
    fetch_box(scan_id, Purchase, id)
  end

  defp fetch_box(%Scan{id: scan_id}, %CashPaidBoxRead{id: id}) do
    fetch_box(scan_id, CashPaidBoxRead, id)
  end

  defp fetch_box(%Scan{id: scan_id}, %Payment{id: id}) do
    fetch_box(scan_id, Payment, id)
  end

  defp fetch_box(scan_id, schema, id) do
    query =
      from b in schema,
        join: r in Row,
        on: r.id == b.row_id,
        join: p in Page,
        on: p.id == r.page_id,
        where: p.scan_id == ^scan_id and b.id == ^id,
        select: {b, p}

    case Repo.one(query) do
      nil -> {:error, :not_found}
      {box, page} -> {:ok, box, page}
    end
  end

  defp update_box(%Purchase{} = box, attrs), do: Repo.update(Purchase.changeset(box, attrs))

  defp update_box(%CashPaidBoxRead{} = box, attrs) do
    Repo.update(CashPaidBoxRead.changeset(box, attrs))
  end

  defp update_cash_paid_box!(%Payment{cash_paid_box_read_id: nil}, _amount), do: :ok

  defp update_cash_paid_box!(%Payment{cash_paid_box_read_id: box_id}, amount) do
    Repo.update_all(
      from(b in CashPaidBoxRead, where: b.id == ^box_id),
      set: [amount: amount, updated_at: now()]
    )
  end

  defp parse_amount(nil), do: {:error, invalid_amount("must be a number")}
  defp parse_amount(%Decimal{} = amount), do: validate_amount(amount)

  defp parse_amount(amount) when is_binary(amount) do
    case Decimal.parse(String.trim(amount)) do
      {decimal, ""} -> validate_amount(decimal)
      _ -> {:error, invalid_amount("must be a number")}
    end
  end

  defp validate_amount(%Decimal{} = amount) do
    case valid_amount(amount) do
      {:ok, amount} ->
        if Decimal.negative?(amount) do
          {:error, invalid_amount("must not be negative")}
        else
          {:ok, amount}
        end

      {:error, message} ->
        {:error, invalid_amount(message)}
    end
  end

  # numeric(10,2) stores at most two decimal places up to 99,999,999.99, and
  # Ecto's decimal cast refuses NaN and Infinity.
  defp valid_amount(%Decimal{coef: coef} = amount) when is_integer(coef) do
    cond do
      Decimal.compare(Decimal.abs(amount), @max_amount) == :gt ->
        {:error, "must be at most 99999999.99"}

      Decimal.scale(amount) > 2 ->
        {:error, "must have at most 2 decimal places"}

      true ->
        {:ok, amount}
    end
  end

  defp valid_amount(_amount), do: {:error, "must be a number"}

  defp invalid_amount(message) do
    %Ecto.Changeset{data: %Purchase{}, params: %{}}
    |> Ecto.Changeset.add_error(:amount, message)
  end

  defp fetch_row(%Scan{id: scan_id}, %Row{id: id}) do
    query =
      from r in Row,
        join: p in Page,
        on: p.id == r.page_id,
        where: p.scan_id == ^scan_id and r.id == ^id,
        select: {r, p}

    case Repo.one(query) do
      nil -> {:error, :not_found}
      {row, page} -> {:ok, row, page}
    end
  end

  defp fetch_page(%Scan{id: scan_id}, %Page{id: id}) do
    case Repo.get_by(Page, id: id, scan_id: scan_id) do
      nil -> {:error, :not_found}
      page -> {:ok, page}
    end
  end

  defp fetch_staff(%Staff{} = staff), do: {:ok, staff}

  defp fetch_staff(sid) when is_binary(sid) do
    case Repo.get(Staff, Staff.normalize_sid(sid)) do
      nil -> {:error, invalid_employee(sid)}
      staff -> {:ok, staff}
    end
  end

  defp fetch_staff(_sid), do: {:error, invalid_employee(nil)}

  defp fetch_scan_payment(scan, payment), do: fetch_box(scan, payment)

  defp with_posted_amount(%Purchase{amount: nil}), do: {:error, :not_found}
  defp with_posted_amount(%Purchase{} = purchase), do: {:ok, purchase}

  defp posted(%Scan{status: status}) when status in @posted_statuses, do: :ok
  defp posted(%Scan{}), do: {:error, :not_posted}

  defp attr(attrs, key) when is_map(attrs) do
    case Map.fetch(attrs, key) do
      {:ok, value} -> value
      :error -> Map.get(attrs, Atom.to_string(key))
    end
  end

  defp positive_amount(value) do
    with {:ok, amount} <- parse_decimal(value, Payment) do
      if Decimal.compare(amount, 0) == :gt do
        {:ok, amount}
      else
        {:error, invalid_for(Payment, :amount, "must be greater than zero")}
      end
    end
  end

  # A claim may be made at zero and in credit, so its payment may be zero.
  defp payment_amount(value, nil), do: positive_amount(value)

  defp payment_amount(value, _payment_claim_id) do
    case parse_decimal(value, Payment) do
      {:ok, amount} ->
        if Decimal.negative?(amount) do
          {:error, invalid_for(Payment, :amount, "must not be negative")}
        else
          {:ok, amount}
        end

      error ->
        error
    end
  end

  defp signed_amount(value) do
    with {:ok, amount} <- parse_decimal(value, Adjustment) do
      if Decimal.equal?(amount, 0) do
        {:error, invalid_for(Adjustment, :amount, "must not be zero")}
      else
        {:ok, amount}
      end
    end
  end

  defp non_negative_amount(value) do
    with {:ok, amount} <- parse_decimal(value, CashCount) do
      if Decimal.negative?(amount) do
        {:error, invalid_for(CashCount, :amount, "must not be negative")}
      else
        {:ok, amount}
      end
    end
  end

  defp non_negative_payment_amount(value) do
    with {:ok, amount} <- parse_decimal(value, Payment) do
      if Decimal.negative?(amount) do
        {:error, invalid_for(Payment, :amount, "must not be negative")}
      else
        {:ok, amount}
      end
    end
  end

  defp parse_decimal(value, schema) do
    case decimal_value(value) do
      {:ok, amount} ->
        case valid_amount(amount) do
          {:ok, amount} -> {:ok, amount}
          {:error, message} -> {:error, invalid_for(schema, :amount, message)}
        end

      :error ->
        {:error, invalid_for(schema, :amount, "must be a number")}
    end
  end

  defp decimal_value(%Decimal{} = amount), do: {:ok, amount}

  defp decimal_value(amount) when is_binary(amount) do
    case Decimal.parse(String.trim(amount)) do
      {decimal, ""} -> {:ok, decimal}
      _ -> :error
    end
  end

  defp decimal_value(_amount), do: :error

  defp payment_method(value) do
    method = string_value(value)

    if method in ~w(cash bank_transfer) do
      {:ok, method}
    else
      {:error, invalid_for(Payment, :method, "must be cash or bank transfer")}
    end
  end

  defp present_reason(reason) when is_binary(reason) do
    case String.trim(reason) do
      "" -> {:error, invalid_for(Adjustment, :reason, "can't be blank")}
      reason -> {:ok, reason}
    end
  end

  defp present_reason(_reason) do
    {:error, invalid_for(Adjustment, :reason, "can't be blank")}
  end

  defp date_or_today(nil, _schema, _field), do: {:ok, Clock.today()}
  defp date_or_today(%Date{} = date, _schema, _field), do: {:ok, date}

  defp date_or_today(value, schema, field) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        {:ok, date}

      {:error, _reason} when value == "" ->
        {:ok, Clock.today()}

      {:error, _reason} ->
        {:error, invalid_for(schema, field, "must be a date")}
    end
  end

  defp date_or_today(_value, schema, field) do
    {:error, invalid_for(schema, field, "must be a date")}
  end

  defp string_value(nil), do: nil
  defp string_value(value) when is_atom(value), do: Atom.to_string(value)
  defp string_value(value) when is_binary(value), do: value
  defp string_value(_value), do: nil

  defp invalid_for(schema, field, message) do
    %Ecto.Changeset{data: struct(schema), params: %{}, action: :insert}
    |> Ecto.Changeset.add_error(field, message)
  end

  defp invalid_employee(sid) do
    %Ecto.Changeset{data: %Row{}, params: %{}}
    |> Ecto.Changeset.add_error(:staff_sid, "does not match a staff member (%{sid})", sid: sid)
  end

  defp update_row(%Row{} = row, attrs), do: Repo.update(Row.changeset(row, attrs))

  defp row_posts_boxes?(%Row{id: id}) do
    Repo.exists?(from b in Purchase, where: b.row_id == ^id and b.review_state != "empty") or
      Repo.exists?(
        from b in CashPaidBoxRead,
          where: b.row_id == ^id and b.review_state != "empty"
      )
  end

  defp row_posts_boxes?(boxes) when is_list(boxes) do
    Enum.any?(boxes, &(&1.review_state != "empty"))
  end

  defp fetch_duplicate_flag(%Scan{id: scan_id}, %DuplicateFlag{id: id}) do
    query =
      from d in DuplicateFlag,
        join: p in Page,
        on: p.id == d.page_id,
        where: d.id == ^id and p.scan_id == ^scan_id,
        select: {d, p}

    case Repo.one(query) do
      nil -> {:error, :not_found}
      {duplicate, page} -> {:ok, duplicate, page}
    end
  end

  # Keep says the two pages differ, which settles the pair in both directions.
  # An open flag on the other page could not be decided once its scan is posted.
  # Exclude settles only this page, so the other page's flag stays as it is.
  defp set_duplicate_decision(%DuplicateFlag{} = duplicate, decision) do
    case Repo.update(DuplicateFlag.changeset(duplicate, %{decision: decision})) do
      {:ok, flag} ->
        close_reverse_open_flags(flag)
        {:ok, flag}

      error ->
        error
    end
  end

  defp close_reverse_open_flags(%DuplicateFlag{
         decision: "keep",
         page_id: page_id,
         matching_page_id: matching_id
       }) do
    Repo.update_all(
      from(d in DuplicateFlag,
        where:
          is_nil(d.decision) and
            ((d.page_id == ^page_id and d.matching_page_id == ^matching_id) or
               (d.page_id == ^matching_id and d.matching_page_id == ^page_id))
      ),
      set: [decision: "keep", updated_at: now()]
    )

    :ok
  end

  defp close_reverse_open_flags(%DuplicateFlag{}), do: :ok

  defp release_duplicate_page(_scan, %Page{excluded_at: nil} = page, _opts), do: {:ok, page}

  defp release_duplicate_page(scan, %Page{exclusion_reason: "duplicate"} = page, opts) do
    include_page(scan, page, opts)
  end

  defp release_duplicate_page(_scan, page, _opts), do: {:ok, page}

  defp exclusion_note(:other, note) when is_binary(note) do
    case String.trim(note) do
      "" -> {:error, :note_required}
      note -> {:ok, note}
    end
  end

  defp exclusion_note(:other, _note), do: {:error, :note_required}
  defp exclusion_note(_reason, _note), do: {:ok, nil}

  ## Post

  defp post_blockers(scan) do
    Enum.flat_map(list_flags(scan), &blocker_for_flag/1) ++ rows_without_staff(scan)
  end

  # The gates Post applies to one page that is currently excluded, as if it
  # were included. Post skips an excluded page, so nothing on it has been
  # checked or decided.
  defp page_post_blockers(%Scan{} = scan, page) do
    page
    |> scan_page_flags(scan)
    |> Enum.flat_map(&blocker_for_flag/1)
    |> Kernel.++(rows_without_staff(page))
  end

  defp scan_page_flags(page, scan) do
    scan
    |> scan_pages()
    |> flags_for(scan, [page.id])
    |> Enum.filter(&(&1.page.id == page.id))
  end

  defp blocker_for_flag(%Flag{kind: :duplicate_page, duplicate: duplicate}),
    do: [{:undecided_duplicate, duplicate}]

  defp blocker_for_flag(flag), do: [{:open_flag, flag}]

  defp rows_without_staff(%Scan{} = scan) do
    from(r in Row,
      join: p in Page,
      on: p.id == r.page_id,
      where: p.scan_id == ^scan.id,
      where: is_nil(p.excluded_at) and is_nil(r.staff_sid),
      order_by: [p.number, r.number]
    )
    |> Repo.all()
    |> Enum.filter(&row_posts_boxes?/1)
    |> Enum.map(&{:row_without_staff, &1})
  end

  defp rows_without_staff(%Page{id: page_id}) do
    from(r in Row, where: r.page_id == ^page_id and is_nil(r.staff_sid), order_by: r.number)
    |> Repo.all()
    |> Enum.filter(&row_posts_boxes?/1)
    |> Enum.map(&{:row_without_staff, &1})
  end

  defp do_post(scan, audit_context) do
    confirm_open_boxes!(scan)
    insert_cash_payments!(scan, audit_context)

    scan =
      scan
      |> Ecto.Changeset.change(
        status: "posted",
        posted_at: now(),
        posted_by_id: actor_id(audit_context)
      )
      |> Repo.update!()

    Audit.log!(audit_context, "app.scan_posted", %{scan_id: scan.id})
    Repo.get!(Scan, scan.id)
  end

  # A box that was never flagged is accepted at its read amount. Marking it
  # confirmed at Post keeps the one review state meaningful and keeps the
  # balance query from guessing. An excluded page is not confirmed: it posts
  # nothing, and including it later runs the same rule for that page alone.
  defp confirm_open_boxes!(scan),
    do: confirm_open_boxes_where(dynamic([b, r, p], p.scan_id == ^scan.id))

  defp confirm_page_open_boxes!(page),
    do: confirm_open_boxes_where(dynamic([b, r, p], p.id == ^page.id))

  defp confirm_open_boxes_where(condition) do
    confirm_boxes!(Purchase, condition)
    confirm_boxes!(CashPaidBoxRead, condition)
  end

  defp confirm_boxes!(schema, condition) do
    from(b in schema,
      join: r in Row,
      on: r.id == b.row_id,
      join: p in Page,
      on: p.id == r.page_id,
      where: is_nil(p.excluded_at) and b.review_state == "open",
      where: ^condition
    )
    |> Repo.all()
    |> Enum.each(fn box ->
      Repo.update!(schema.changeset(box, %{review_state: "confirmed", amount: box.read_amount}))
    end)
  end

  defp insert_cash_payments!(scan, audit_context, page_id \\ nil) do
    from(b in CashPaidBoxRead,
      join: r in Row,
      on: r.id == b.row_id,
      join: p in Page,
      on: p.id == r.page_id,
      where: p.scan_id == ^scan.id,
      where: is_nil(p.excluded_at) and b.review_state in ^@posting_review_states,
      where: not is_nil(b.amount),
      select: {b, r.staff_sid}
    )
    |> maybe_page(page_id)
    |> Repo.all()
    |> Enum.each(fn {box, staff_sid} ->
      attrs = %{
        staff_sid: staff_sid,
        amount: box.amount,
        method: "cash",
        received_on: scan.collected_on,
        recorded_by_id: actor_id(audit_context),
        row_id: box.row_id,
        cash_paid_box_read_id: box.id
      }

      %Payment{}
      |> Payment.changeset(attrs)
      |> Repo.insert!()
    end)
  end

  defp maybe_page(query, nil), do: query

  defp maybe_page(query, page_id) do
    where(query, [b, r, p], p.id == ^page_id)
  end

  ## Balance query

  @doc false
  @spec counted_purchases_query() :: Ecto.Query.t()
  def counted_purchases_query do
    from(pu in Purchase,
      join: r in Row,
      on: r.id == pu.row_id,
      join: p in Page,
      on: p.id == r.page_id,
      join: s in Scan,
      on: s.id == p.scan_id,
      where: is_nil(p.excluded_at) and s.status in ^@posted_statuses,
      where: pu.review_state in ^@posting_review_states,
      where: not is_nil(pu.amount) and not is_nil(r.staff_sid)
    )
  end

  @doc false
  @spec counted_payments_query() :: Ecto.Query.t()
  def counted_payments_query do
    from(pay in Payment,
      left_join: r in Row,
      on: r.id == pay.row_id,
      left_join: p in Page,
      on: p.id == r.page_id,
      where: is_nil(pay.row_id) or is_nil(p.excluded_at)
    )
  end

  defp purchases_total_query(as_of) do
    query =
      counted_purchases_query()
      |> group_by([pu, r], r.staff_sid)
      |> select([pu, r], %{staff_sid: r.staff_sid, amount: sum(pu.amount), direction: 1})

    if as_of do
      where(query, [pu, r, p, s], s.collected_on <= ^as_of)
    else
      query
    end
  end

  defp payments_total_query(as_of) do
    query =
      counted_payments_query()
      |> group_by([pay], pay.staff_sid)
      |> select([pay], %{staff_sid: pay.staff_sid, amount: sum(pay.amount), direction: -1})

    if as_of do
      where(query, [pay], pay.received_on <= ^as_of)
    else
      query
    end
  end

  defp adjustments_total_query(as_of) do
    query =
      from(a in Adjustment,
        group_by: a.staff_sid,
        select: %{staff_sid: a.staff_sid, amount: sum(a.amount), direction: 1}
      )

    if as_of do
      where(query, [a], a.entry_date <= ^as_of)
    else
      query
    end
  end

  ## Small helpers

  defp boxes_for(_schema, []), do: []

  defp boxes_for(schema, row_ids) do
    Repo.all(from b in schema, where: b.row_id in ^row_ids)
  end

  defp confident_cells?([], _threshold), do: false

  defp confident_cells?(cells, threshold) do
    Enum.all?(cells, fn cell ->
      char = cell["char"]
      score = cell["score"]

      is_binary(char) and is_number(score) and score >= threshold
    end)
  end

  defp complete_sid?(sid) when is_binary(sid) do
    byte_size(sid) == 7 and not String.contains?(sid, "?")
  end

  defp complete_sid?(_sid), do: false

  defp sid_of(%Staff{sid: sid}), do: sid
  defp sid_of(sid) when is_binary(sid), do: Staff.normalize_sid(sid)

  defp actor_id(%AuditLog{user_id: nil, user: %{id: id}}), do: id
  defp actor_id(%AuditLog{user_id: id}), do: id

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
