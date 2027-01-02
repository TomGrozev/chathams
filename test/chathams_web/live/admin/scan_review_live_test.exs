defmodule ChathamsWeb.Admin.ScanReviewLiveTest.UnavailableDirectory do
  @behaviour Chathams.Directory

  @impl true
  def search(_query), do: {:error, :unavailable}

  @impl true
  def lookup(_sid), do: {:error, :unavailable}
end

defmodule ChathamsWeb.Admin.ScanReviewLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures
  import Chathams.DirectoryFixtures
  import Chathams.ScansFixtures

  alias Chathams.Ledger
  alias Chathams.Repo
  alias Chathams.Scan.{BoxRead, PageRead, RowRead}
  alias Chathams.Scans

  setup %{conn: conn} do
    start_supervised!(Chathams.Directory.InMemory)
    {:ok, conn, user} = log_in_admin(conn)
    staff = staff_fixture()

    scan =
      ingested([
        page(1, [
          row(1, staff.sid, [
            box(:price_box, 1, "1.20", score: 0.5, cuts: [4]),
            box(:price_box, 2, "4.30", score: 0.6),
            box(:cash_paid_box, 1, "5.00")
          ])
        ])
      ])

    [%{rows: [%{boxes: [b1, b2, _cash]}]}] = Ledger.list_review_pages(scan)
    {:ok, conn: conn, user: user, staff: staff, scan: scan, b1: b1, b2: b2}
  end

  test "opens on the first flag and confirms with Enter, then moves on", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")

    assert has_element?(view, "#box-p-#{ctx.b1.id}[aria-pressed=true]")
    assert has_element?(view, "#commit", "Confirm 1.20")
    assert has_element?(view, "#box-characters", "0.50")
    assert has_element?(view, "#flags-left", "2 flags left")

    view |> form("#amount-form", %{amount: "1.20"}) |> render_submit()

    assert has_element?(view, "#box-p-#{ctx.b2.id}[aria-pressed=true]")
    assert has_element?(view, "#flags-left", "1 flag left")
  end

  test "a changed amount saves, and a bad one shows the hint", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")
    view |> element("#box-p-#{ctx.b2.id}") |> render_click()

    view |> form("#amount-form", %{amount: "4.80"}) |> render_change()
    assert has_element?(view, "#commit", "Save 4.80")

    view |> form("#amount-form", %{amount: "abc"}) |> render_submit()
    assert has_element?(view, "#amount-error", "Type an amount like 4.80.")

    view |> form("#amount-form", %{amount: "4.80"}) |> render_submit()
    assert has_element?(view, "#box-p-#{ctx.b2.id}", "4.80")
  end

  test "arrow keys move to the next box and an empty box can be filled", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")

    view |> element("#box-p-#{ctx.b2.id}") |> render_keydown(%{"key" => "ArrowRight"})
    assert has_element?(view, "#card-title", "price box 3")

    view |> form("#amount-form", %{amount: "2.00"}) |> render_submit()
    assert Decimal.equal?(Ledger.will_post(ctx.scan).purchase_total, "7.50")
  end

  test "mark unreadable keeps a flag, and Post is off with a checklist", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")

    view |> element("#mark-unreadable") |> render_click()
    assert has_element?(view, "#post-scan[disabled]")
    assert has_element?(view, "#check-unreadable", "1 box marked unreadable")
    assert has_element?(view, "#flags-left", "2 flags left")

    view |> element("#will-post-toggle") |> render_click()
    refute has_element?(view, "#will-post-detail")
    assert has_element?(view, "#will-post-line", "purchase")
  end

  test "an inked box with no amount shows its image, blocks Post, and posts the typed value",
       ctx do
    scan =
      ingested([
        page(1, [
          row(1, ctx.staff.sid, [
            box(:price_box, 1, "1.20"),
            box(:price_box, 2, nil)
          ])
        ])
      ])

    [%{rows: [%{boxes: [_, unreadable]}]}] = Ledger.list_review_pages(scan)
    assert unreadable.review_state == "unreadable"

    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{scan.id}/review")

    assert has_element?(view, "#box-p-#{unreadable.id}[aria-pressed=true]")
    assert has_element?(view, "#card-title", "price box 2")
    assert has_element?(view, "#box-crop img")
    assert has_element?(view, "#post-scan[disabled]")

    view |> form("#amount-form", %{amount: "2.00"}) |> render_submit()
    assert Decimal.equal?(Ledger.will_post(scan).purchase_total, "3.20")
    refute has_element?(view, "#post-scan[disabled]")

    view |> element("#post-scan") |> render_click()
    view |> element("#post-confirm") |> render_click()
    assert Scans.get_scan!(scan.id).status == "posted"
    assert Decimal.equal?(Ledger.balance(ctx.staff), "3.20")
  end

  test "an inked box with no amount can be marked empty and then posts without it", ctx do
    scan =
      ingested([
        page(1, [
          row(1, ctx.staff.sid, [
            box(:price_box, 1, "1.20"),
            box(:price_box, 2, nil)
          ])
        ])
      ])

    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{scan.id}/review")
    assert has_element?(view, "#post-scan[disabled]")

    view |> element("#mark-empty") |> render_click()
    assert Decimal.equal?(Ledger.will_post(scan).purchase_total, "1.20")
    refute has_element?(view, "#post-scan[disabled]")

    view |> element("#post-scan") |> render_click()
    view |> element("#post-confirm") |> render_click()
    assert Scans.get_scan!(scan.id).status == "posted"
    assert Decimal.equal?(Ledger.balance(ctx.staff), "1.20")
  end

  test "posting asks for confirmation and leaves the scan read only", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")

    view |> element("#mark-empty") |> render_click()
    view |> form("#amount-form", %{amount: "4.30"}) |> render_submit()
    refute has_element?(view, "#post-scan[disabled]")

    view |> element("#post-scan") |> render_click()
    assert has_element?(view, "#post-dialog", "This posts: 1 purchase, $4.30")

    view |> element("#post-confirm") |> render_click()
    assert has_element?(view, "#posted-banner", ctx.user.email)
    refute has_element?(view, "#amount-form")
    assert Scans.get_scan!(ctx.scan.id).status == "posted"
  end

  test "page cards name the sheet a page was read from", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")

    assert has_element?(view, "#page-name-1", "Staff sheet")
    assert has_element?(view, "#page-chip-1", "2 to check")
  end

  test "an excluded page stays shown and can be included again", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")

    view |> element("#exclude-page") |> render_click()
    view |> form("#exclude-form", %{exclusion: %{reason: "other", note: ""}}) |> render_submit()
    assert has_element?(view, "#exclude-dialog")

    view |> form("#exclude-form", %{exclusion: %{reason: "blank_page"}}) |> render_submit()
    assert has_element?(view, "#page-excluded-1", "Blank page")
    assert has_element?(view, "#page-chip-1", "Excluded")

    view |> element("#include-page") |> render_click()
    refute has_element?(view, "#page-excluded-1")
  end

  test "opens a read scan whose reading was never ingested and shows its flags", %{
    conn: conn,
    staff: staff
  } do
    scan = scan_fixture(%{original_file_name: "fresh.pdf", status: "reading"})

    :ok =
      Scans.record_reading(scan, [
        page(1, [row(1, staff.sid, [box(:price_box, 1, "2.10", score: 0.5)])])
      ])

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")

    assert has_element?(view, "#flags-left", "1 flag left")
    assert has_element?(view, "#box-characters", "0.50")
    assert Decimal.equal?(Ledger.will_post(scan).purchase_total, "2.10")
  end

  test "a scan address that is not a number answers like a missing scan", %{conn: conn} do
    assert_raise Ecto.NoResultsError, fn ->
      live(conn, "/admin/scans/not-a-number/review")
    end
  end

  test "excluding a page that no longer exists shows an error and reloads the scan", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")

    render_click(view, "exclude_page", %{
      "exclusion" => %{"page" => "999999", "reason" => "blank_page", "note" => ""}
    })

    assert render(view) =~ "That page no longer exists on this scan."
    assert has_element?(view, "#page-1")
  end

  test "including a page that no longer exists shows an error and reloads the scan", ctx do
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")

    render_click(view, "include_page", %{"page" => "999999"})

    assert render(view) =~ "That page no longer exists on this scan."
    assert has_element?(view, "#page-1")
  end

  test "a duplicate page names the scan it matches and the compare view decides it", %{
    conn: conn,
    staff: staff
  } do
    later = duplicate_of_earlier_scan(staff)

    {:ok, view, _html} = live(conn, "/admin/scans/#{later.id}/review")

    assert has_element?(view, "#duplicate-match", "page 1 of earlier.pdf")
    assert has_element?(view, "#page-name-1", "Duplicate")

    duplicate = later |> Ledger.list_flags() |> Enum.find_value(& &1.duplicate)

    view |> element("#duplicate-compare-open-#{duplicate.id}") |> render_click()
    assert has_element?(view, "#duplicate-compare-overlay-#{duplicate.id}")

    # One Escape press reaches both window listeners: the compare view closes
    # and the parent leaves a duplicate flag selected, so the admin keeps
    # their place in the queue.
    view
    |> element("#duplicate-compare-overlay-#{duplicate.id}")
    |> render_keydown(%{"key" => "Escape"})

    view |> element("#review") |> render_keydown(%{"key" => "Escape"})
    refute has_element?(view, "#duplicate-compare-overlay-#{duplicate.id}")
    assert has_element?(view, "#duplicate-match")

    view |> element("#duplicate-compare-open-#{duplicate.id}") |> render_click()
    view |> element("#duplicate-compare-exclude-#{duplicate.id}") |> render_click()

    refute has_element?(view, "#duplicate-compare-open-#{duplicate.id}")
    assert Ledger.list_flags(later) == []
    assert has_element?(view, "#page-chip-1", "Excluded")
  end

  test "the Compare pages link opens the compare view for the duplicate", %{
    conn: conn,
    staff: staff
  } do
    later = duplicate_of_earlier_scan(staff)

    # Mount ingests the scan, which is what raises the duplicate flag.
    {:ok, view, _html} = live(conn, "/admin/scans/#{later.id}/review")
    duplicate = later |> Ledger.list_flags() |> Enum.find_value(& &1.duplicate)

    view |> element("#compare-pages") |> render_click()
    assert has_element?(view, "#duplicate-compare-overlay-#{duplicate.id}")
  end

  test "settles an excluded page of a posted scan and includes it once", %{
    conn: conn,
    staff: staff
  } do
    newcomer = staff_fixture()
    {posted, page} = posted_with_open_excluded_page(staff)

    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review?page=2")
    [box_flag, row_flag] = Ledger.list_excluded_page_flags(posted, page)
    assert has_element?(view, "#include-effect", "This scan is posted.")
    assert has_element?(view, "#settle-p-#{box_flag.box.id}[aria-current=true]")
    assert has_element?(view, "#settle-r-#{row_flag.row.id}")

    view |> element("#include-page") |> render_click()
    assert render(view) =~ "Page 2 is still excluded. Left to settle:"

    duplicate =
      posted |> Ledger.list_excluded_page_flags(page) |> Enum.find_value(& &1.duplicate)

    assert has_element?(view, "#settle-d-#{duplicate.id}")

    view |> form("#amount-form", %{amount: "4.00"}) |> render_submit()
    assert has_element?(view, "#settle-r-#{row_flag.row.id}[aria-current=true]")

    view |> form("#owner-search", %{query: newcomer.sid}) |> render_change()
    view |> element("#owner-0") |> render_click()
    assert has_element?(view, "#settle-d-#{duplicate.id}[aria-current=true]")
    assert has_element?(view, "#keep-effect", "Keep also includes this page")
    assert Decimal.equal?(Ledger.balance(staff), "11.00")

    view |> element("#duplicate-compare-open-#{duplicate.id}") |> render_click()
    view |> element("#duplicate-compare-keep-#{duplicate.id}") |> render_click()

    assert render(view) =~ "Page 2 included."
    assert has_element?(view, "#page-chip-2", "Done")
    refute has_element?(view, "#include-page")
    assert Decimal.equal?(Ledger.balance(staff), "21.00")
    assert Decimal.equal?(Ledger.balance(newcomer), "1.50")

    # The page is posted now, so an event sent without its control is refused.
    render_click(view, "select", %{"ref" => "p-#{box_flag.box.id}"})
    refute has_element?(view, "#amount-form")
    render_submit(view, "commit", %{"ref" => "p-#{box_flag.box.id}", "amount" => "9.00"})
    assert render(view) =~ "This scan is already posted."
    assert Decimal.equal?(Ledger.balance(staff), "21.00")
  end

  test "says what is left when Keep does not include the page", %{conn: conn, staff: staff} do
    {posted, page} = posted_with_open_excluded_page(staff)
    {:error, {:blocked, _blockers}} = Ledger.include_page(posted, page)

    duplicate =
      posted |> Ledger.list_excluded_page_flags(page) |> Enum.find_value(& &1.duplicate)

    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review?page=2")
    view |> element("#settle-d-#{duplicate.id}") |> render_click()
    view |> element("#duplicate-compare-open-#{duplicate.id}") |> render_click()
    view |> element("#duplicate-compare-keep-#{duplicate.id}") |> render_click()

    assert render(view) =~ "Decision saved. Page 2 is still excluded. Left to settle:"
    assert has_element?(view, "#page-chip-2", "Excluded")
    refute has_element?(view, "#settle-d-#{duplicate.id}")
    assert has_element?(view, "#include-page")
  end

  test "a page excluded after Post is read only and can be included", %{
    conn: conn,
    staff: staff
  } do
    boxes = [box(:price_box, 1, "5.00"), box(:cash_paid_box, 1, "2.00")]
    {:ok, posted} = [page(1, [row(1, staff.sid, boxes)])] |> ingested() |> Ledger.post_scan()
    [%{page: page, rows: [%{boxes: [price, _cash]}]}] = Ledger.list_review_pages(posted)
    {:ok, _excluded} = Ledger.exclude_page(posted, page, :blank_page)

    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review")
    assert has_element?(view, "#include-effect", "its boxes are read only")

    view |> element("#box-p-#{price.id}") |> render_click()
    refute has_element?(view, "#amount-form")
    render_click(view, "mark", %{"ref" => "p-#{price.id}", "as" => "empty"})
    assert render(view) =~ "This scan is already posted."

    view |> element("#include-page") |> render_click()
    assert Decimal.equal?(Ledger.balance(staff), "3.00")
    assert [_payment] = Ledger.payments_for_scan(posted)
  end

  test "Enter in the owner search matches only results for the text in the field", %{
    conn: conn,
    staff: staff
  } do
    newcomer = staff_fixture()
    {posted, page} = posted_with_open_excluded_page(staff)
    [_box_flag, row_flag] = Ledger.list_excluded_page_flags(posted, page)
    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review?page=2")
    view |> element("#settle-r-#{row_flag.row.id}") |> render_click()

    view |> form("#owner-search", %{query: staff.sid}) |> render_change()
    assert has_element?(view, "#owner-0", staff.sid)

    # The submit overtakes the debounced search for the new text.
    view |> form("#owner-search", %{query: newcomer.sid}) |> render_submit()
    assert has_element?(view, "#owner-0", newcomer.sid)
    assert has_element?(view, "#owner-search-hint[role=status]", "Press Enter again")
    assert row_owner(posted, row_flag.row.id) == nil

    view |> form("#owner-search", %{query: newcomer.sid}) |> render_submit()
    assert row_owner(posted, row_flag.row.id) == newcomer.sid
  end

  test "a late click on an owner never matches another person or row", %{
    conn: conn,
    staff: staff
  } do
    newcomer = staff_fixture()
    {posted, page} = posted_with_open_excluded_page(staff)
    [box_flag, row_flag] = Ledger.list_excluded_page_flags(posted, page)
    row_ref = "r-#{row_flag.row.id}"
    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review?page=2")
    view |> element("#settle-#{row_ref}") |> render_click()
    view |> form("#owner-search", %{query: newcomer.sid}) |> render_change()

    # The click was made on results that the search has since replaced.
    render_click(view, "pick_owner", %{"ref" => row_ref, "sid" => staff.sid})
    assert render(view) =~ "The search results changed."
    assert row_owner(posted, row_flag.row.id) == nil

    # The click was made on a row that is no longer open.
    other_ref = "r-#{box_flag.box.row_id}"
    render_click(view, "pick_owner", %{"ref" => other_ref, "sid" => newcomer.sid})
    assert row_owner(posted, row_flag.row.id) == nil

    view |> element("#owners button", newcomer.sid) |> render_click()
    assert row_owner(posted, row_flag.row.id) == newcomer.sid
  end

  test "a second click on a mark never reaches the next box", ctx do
    for as <- ["empty", "unreadable"] do
      {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")
      view |> element("#box-p-#{ctx.b1.id}") |> render_click()
      view |> element("#mark-#{as}") |> render_click()
      assert has_element?(view, "#box-p-#{ctx.b2.id}[aria-pressed=true]")

      render_click(view, "mark", %{"ref" => "p-#{ctx.b1.id}", "as" => as})
      assert has_element?(view, "#box-p-#{ctx.b2.id}[aria-pressed=true]")
      assert has_element?(view, "#commit", "Confirm 4.30")
    end

    [%{rows: [%{boxes: boxes}]}] = Ledger.list_review_pages(ctx.scan)
    assert Enum.find(boxes, &(&1.id == ctx.b2.id)).review_state == "open"
  end

  test "an amount typed for one box never reaches another box", ctx do
    typed = %{"ref" => "p-#{ctx.b2.id}", "amount" => "9.99"}

    # A reconnect opens the first flag and replays the form of the box that was
    # open before it.
    {:ok, view, _html} = live(ctx.conn, "/admin/scans/#{ctx.scan.id}/review")
    render_change(view, "draft", typed)
    assert has_element?(view, "#commit", "Confirm 1.20")

    render_submit(view, "commit", typed)
    assert has_element?(view, "#box-p-#{ctx.b1.id}[aria-pressed=true]")
    assert Decimal.equal?(Ledger.will_post(ctx.scan).purchase_total, "5.50")

    view |> element("#box-p-#{ctx.b2.id}") |> render_click()
    render_change(view, "draft", typed)
    assert has_element?(view, "#commit", "Save 9.99")
    assert has_element?(view, "#amount-form input[name=ref][value='p-#{ctx.b2.id}']")
  end

  test "the Post dialog gives both totals, the changed balances and the excluded pages", %{
    conn: conn,
    staff: staff
  } do
    boxes = [box(:price_box, 1, "4.30"), box(:cash_paid_box, 1, "5.00")]

    scan =
      ingested([
        page(1, [row(1, staff.sid, boxes)]),
        page(2, [row(1, staff.sid, [box(:price_box, 1, "9.00")])])
      ])

    [_first, %{page: page}] = Ledger.list_review_pages(scan)
    {:ok, _page} = Ledger.exclude_page(scan, page, :blank_page)

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")
    view |> element("#post-scan") |> render_click()

    assert has_element?(view, "#post-dialog", "1 purchase, $4.30")
    assert has_element?(view, "#post-dialog", "1 cash payment, $5.00")
    assert has_element?(view, "#post-dialog", "balances change for 1 staff")
    assert has_element?(view, "#post-excluded", "Page 2")
  end

  test "compares the open boxes of a posted scan's excluded page", %{conn: conn, staff: staff} do
    {posted, page} = posted_with_open_excluded_page(staff)
    {:error, {:blocked, _blockers}} = Ledger.include_page(posted, page)
    duplicate = posted |> Ledger.list_excluded_page_flags(page) |> Enum.find_value(& &1.duplicate)

    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review?page=2")
    view |> element("#settle-d-#{duplicate.id}") |> render_click()
    view |> element("#duplicate-compare-open-#{duplicate.id}") |> render_click()

    assert has_element?(view, "#duplicate-compare-overlay-#{duplicate.id}", "3 of 3 sample boxes")
  end

  test "a missed amount on a blank row is entered and matched to its owner", %{
    conn: conn,
    staff: staff
  } do
    newcomer = staff_fixture()
    boxes = [box(:price_box, 1, "5.00")]
    scan = ingested([page(1, [row(1, staff.sid, boxes), blank_row(2), row(3, staff.sid, [])])])
    [%{rows: [_printed, %{row: blank}, _unused]}] = Ledger.list_review_pages(scan)

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")
    assert has_element?(view, "#row-ref-r-#{blank.id}", "Blank row")

    view |> element("#box-e-#{blank.id}-price_box-3") |> render_click()
    assert has_element?(view, "#card-title", "Page 1, row 2, price box 3")

    view |> form("#amount-form", %{amount: "2.50"}) |> render_submit()
    assert Decimal.equal?(Ledger.will_post(scan).purchase_total, "7.50")

    # The amount needs an owner now, so the row is the next item and blocks Post.
    assert has_element?(view, "#card-title", "Page 1, row 2")
    assert has_element?(view, "#post-scan[disabled]")

    view |> form("#owner-search", %{query: newcomer.sid}) |> render_change()
    view |> element("#owners button", newcomer.sid) |> render_click()
    assert row_owner(scan, blank.id) == newcomer.sid
    refute has_element?(view, "#post-scan[disabled]")
  end

  test "a row without amounts leads to its boxes instead of an owner", %{conn: conn, staff: staff} do
    boxes = [box(:price_box, 1, "5.00")]
    scan = ingested([page(1, [row(1, staff.sid, boxes), blank_row(2), row(3, staff.sid, [])])])
    [%{rows: [%{boxes: [filled]}, %{row: blank}, _unused]}] = Ledger.list_review_pages(scan)

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")
    view |> element("#row-ref-r-#{blank.id}") |> render_click()
    refute has_element?(view, "#owner-search")
    refute has_element?(view, "#create-staff")

    view |> element("#enter-missed-amount") |> render_click()
    assert has_element?(view, "#card-title", "Page 1, row 2, price box 1")

    view |> element("#box-p-#{filled.id}") |> render_keydown(%{"key" => "ArrowDown"})
    assert has_element?(view, "#card-title", "Page 1, row 2, price box 1")
  end

  test "a blank row of a posted scan is read only", %{conn: conn, staff: staff} do
    boxes = [box(:price_box, 1, "5.00")]
    scan = ingested([page(1, [row(1, staff.sid, boxes), blank_row(2)])])
    {:ok, posted} = Ledger.post_scan(scan)
    [%{rows: [_printed, %{row: blank}]}] = Ledger.list_review_pages(posted)

    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review")
    view |> element("#row-ref-r-#{blank.id}") |> render_click()
    refute has_element?(view, "#enter-missed-amount")

    view |> element("#box-e-#{blank.id}-price_box-1") |> render_click()
    assert has_element?(view, "#card-title", "Page 1, row 2, price box 1")
    refute has_element?(view, "#amount-form")
  end

  test "create staff shows each error beside its field and keeps what was typed", %{
    conn: conn,
    staff: staff
  } do
    {scan, row} = scan_with_unmatched_row()
    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")

    view
    |> form("#create-staff", %{first_name: "Ana", last_name: "Reyes", sid: staff.sid})
    |> render_submit()

    assert has_element?(view, "#create-staff_sid-error", "A staff member already has this sid.")
    assert has_element?(view, "#create-staff_sid[aria-invalid=true][value=#{staff.sid}]")
    assert has_element?(view, "#create-staff_sid[aria-describedby=create-staff_sid-error]")
    assert has_element?(view, "#create-staff_first_name[value=Ana]")
    assert has_element?(view, "label[for=create-staff_first_name]", "First name")

    view
    |> form("#create-staff", %{first_name: " ", last_name: "Reyes", sid: "AB1"})
    |> render_submit()

    assert has_element?(view, "#create-staff_first_name-error", "can't be blank")
    assert has_element?(view, "#create-staff_sid-error", "should be 7 character(s)")
    refute has_element?(view, "#create-staff_last_name-error")
    assert row_owner(scan, row.id) == nil

    view
    |> form("#create-staff", %{first_name: "Ana", last_name: "Reyes", sid: "anreye1"})
    |> render_submit()

    assert row_owner(scan, row.id) == "ANREYE1"
  end

  test "typed staff details outlast an owner search but never reach another row", %{conn: conn} do
    {scan, row} = scan_with_unmatched_row()
    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")

    view |> form("#create-staff", %{first_name: "Ana"}) |> render_change()
    view |> form("#owner-search", %{query: "nobody"}) |> render_change()
    assert has_element?(view, "#create-staff_first_name[value=Ana]")

    # A second click on Create staff arrives after the first moved on.
    late = %{"ref" => "r-0", "first_name" => "Bo", "last_name" => "Li", "sid" => "BOLIIII"}
    render_change(view, "draft_staff", late)
    render_submit(view, "create_staff", late)
    assert has_element?(view, "#create-staff_first_name[value=Ana]")
    assert row_owner(scan, row.id) == nil
  end

  test "the posted banner names an excluded page only while it can still change", %{
    conn: conn,
    staff: staff
  } do
    filled = page(1, [row(1, staff.sid, [box(:price_box, 1, "5.00")])])
    unread = %{page(2, []) | status: :missing_markers}
    scan = ingested([filled, unread])
    [_first, %{page: page}] = Ledger.list_review_pages(scan)
    {:ok, _page} = Ledger.exclude_page(scan, page, :unreadable)
    {:ok, posted} = Ledger.post_scan(scan)

    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review")
    assert has_element?(view, "#posted-banner", "This scan is now read only.")
    refute has_element?(view, "#posted-banner", "excluded")

    {posted, _page} = posted_with_open_excluded_page(staff)
    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review")
    assert has_element?(view, "#posted-banner", "Its included pages are read only.")

    assert has_element?(
             view,
             "#posted-banner",
             "Page 2 is excluded, with 2 items to settle before you can include it."
           )
  end

  test "the posted banner says when an excluded page has nothing to settle", %{
    conn: conn,
    staff: staff
  } do
    boxes = [box(:price_box, 1, "5.00")]
    {:ok, posted} = [page(1, [row(1, staff.sid, boxes)])] |> ingested() |> Ledger.post_scan()
    [%{page: page}] = Ledger.list_review_pages(posted)
    {:ok, _excluded} = Ledger.exclude_page(posted, page, :blank_page)

    {:ok, view, _html} = live(conn, "/admin/scans/#{posted.id}/review")

    assert has_element?(
             view,
             "#posted-banner",
             "Page 1 is excluded, with nothing left to settle."
           )
  end

  test "a failed Directory import shows its error on the row card", %{conn: conn} do
    {scan, _row} = scan_with_unmatched_row()
    entry_fixture(%{sid: "NEW0002", first_name: "", last_name: "Li"})
    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")

    view |> form("#owner-search", %{query: "NEW0002"}) |> render_change()
    view |> element("#owner-0") |> render_click()

    assert has_element?(view, "#row-error", "first_name can't be blank")
  end

  test "a failed staff match shows its error on the row card", %{conn: conn} do
    newcomer = staff_fixture()
    {scan, row} = scan_with_unmatched_row()
    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")

    view |> form("#owner-search", %{query: newcomer.sid}) |> render_change()
    assert has_element?(view, "#owner-0", newcomer.sid)
    Repo.delete!(newcomer)

    view |> element("#owner-0") |> render_click()

    assert has_element?(view, "#row-error")
    assert row_owner(scan, row.id) == nil
  end

  test "the owner search says when the Directory is unavailable and keeps local staff", %{
    conn: conn,
    staff: staff
  } do
    {scan, _row} = scan_with_unmatched_row()
    config = Application.fetch_env!(:chathams, Chathams.Directory)

    Application.put_env(
      :chathams,
      Chathams.Directory,
      Keyword.put(config, :adapter, ChathamsWeb.Admin.ScanReviewLiveTest.UnavailableDirectory)
    )

    on_exit(fn -> Application.put_env(:chathams, Chathams.Directory, config) end)

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/review")
    view |> form("#owner-search", %{query: staff.sid}) |> render_change()

    assert has_element?(view, "#directory-unavailable", "The Directory is unavailable")
    assert has_element?(view, "#owner-0", staff.sid)
  end

  defp scan_with_unmatched_row do
    scan = ingested([page(1, [row(1, "NEW0001", [box(:price_box, 1, "1.50")])])])
    [%{rows: [%{row: row}]}] = Ledger.list_review_pages(scan)
    {scan, row}
  end

  defp row_owner(scan, row_id) do
    Enum.find_value(Ledger.list_review_pages(scan), fn %{rows: rows} ->
      Enum.find_value(rows, fn %{row: row} -> row.id == row_id && row.staff_sid end)
    end)
  end

  # Page 1 posts 5.00. Page 2 is excluded with an open box and a row without a
  # staff member, and a scan posted later holds the same three other boxes.
  defp posted_with_open_excluded_page(staff) do
    same_boxes = fn ->
      for {amount, number} <- Enum.with_index(["1.00", "2.00", "3.00"], 1),
          do: box(:price_box, number, amount)
    end

    scan =
      ingested([
        page(1, [row(1, staff.sid, [box(:price_box, 1, "5.00")])]),
        page(2, [
          row(1, staff.sid, same_boxes.() ++ [box(:price_box, 4, "4.00", score: 0.5)]),
          row(2, "NEW0001", [box(:price_box, 1, "1.50")])
        ])
      ])

    [_first, %{page: page}] = Ledger.list_review_pages(scan)
    {:ok, page} = Ledger.exclude_page(scan, page, :duplicate)
    {:ok, posted} = Ledger.post_scan(scan)
    other = ingested([page(1, [row(1, staff.sid, same_boxes.())])])
    {:ok, _other} = Ledger.post_scan(other)
    {posted, page}
  end

  defp duplicate_of_earlier_scan(staff) do
    boxes = fn ->
      [
        box(:price_box, 1, "1.00"),
        box(:price_box, 2, "2.00"),
        box(:price_box, 3, "3.00")
      ]
    end

    earlier = scan_fixture(%{original_file_name: "earlier.pdf", status: "reading"})
    :ok = Scans.record_reading(earlier, [page(1, [row(1, staff.sid, boxes.())])])
    {:ok, _earlier} = Ledger.ingest_scan(Scans.get_scan_with_pages!(earlier.id))

    later = scan_fixture(%{original_file_name: "later.pdf", status: "reading"})
    :ok = Scans.record_reading(later, [page(1, [row(1, staff.sid, boxes.())])])
    later
  end

  defp ingested(reads) do
    scan = scan_fixture(%{status: "reading"})
    :ok = Scans.record_reading(scan, reads)
    {:ok, scan} = Ledger.ingest_scan(Scans.get_scan_with_pages!(scan.id))
    scan
  end

  defp page(number, rows) do
    %PageRead{
      number: number,
      status: :ok,
      image: <<137, 80, 78, 71, number>>,
      width_px: 2480,
      height_px: 3508,
      dpi: 300,
      template: Chathams.Sheet.Template,
      template_version: 1,
      markers: [],
      rows: rows
    }
  end

  defp row(number, sid, boxes) do
    %RowRead{
      number: number,
      kind: :printed,
      sid: sid,
      sid_source: :qr_code,
      cells: [],
      boxes: boxes
    }
  end

  defp blank_row(number) do
    %RowRead{
      number: number,
      kind: :blank,
      sid: "???????",
      sid_source: :sid_cells,
      cells: [],
      boxes: []
    }
  end

  defp box(kind, number, amount, opts \\ []) do
    score = Keyword.get(opts, :score, 0.99)

    characters =
      Keyword.get(
        opts,
        :characters,
        if(amount, do: [%{char: "1", score: score, x_px: 0}], else: [])
      )

    %BoxRead{
      kind: kind,
      number: number,
      amount: amount && Decimal.new(amount),
      characters: characters,
      score: score,
      cuts: Keyword.get(opts, :cuts, []),
      crop: Keyword.get(opts, :crop, <<1, 2, 3>>)
    }
  end

  defp log_in_admin(conn) do
    email = "admin-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Blank.Accounts.register_user(%{email: email, password: "Str0ng!Passw0rd"})

    {:ok, user} =
      user |> Ecto.Changeset.change(roles: [:system_admin]) |> Chathams.Repo.update()

    token = Blank.Accounts.generate_user_session_token(user)
    {:ok, Plug.Test.init_test_session(conn, %{"user_token" => token}), user}
  end
end
