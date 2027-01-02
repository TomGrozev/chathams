defmodule ChathamsWeb.Admin.CorrectionsLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures
  import Chathams.LedgerFixtures
  import Chathams.LedgerFixtures

  alias Blank.Audit
  alias Chathams.Ledger
  alias Chathams.Scans

  setup %{conn: conn} do
    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  test "corrects a posted amount with a reason", %{conn: conn, user: user} do
    staff = staff_fixture()
    {scan, purchase} = posted_scan(staff, "10.00")

    {:ok, view, html} = live(conn, "/admin/scans/#{scan.id}/corrections")
    assert html =~ "Page 1, row 1, box 1"
    assert html =~ "10.00"

    view
    |> form("#correct-purchase-#{purchase.id}",
      purchase_id: purchase.id,
      amount: "7.50",
      reason: "Late-found error"
    )
    |> render_submit()

    assert [corrected] = Ledger.list_purchases(scan)
    assert Decimal.equal?(corrected.amount, Decimal.new("7.50"))
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("7.50"))

    assert [log] = Audit.list_all(where: [action: "app.purchase_corrected"])
    assert log.actor_email == user.email
    assert log.params["old_amount"] == "10.00"
    assert log.params["new_amount"] == "7.50"
    assert log.params["reason"] == "Late-found error"
  end

  test "refuses a correction without a reason", %{conn: conn} do
    staff = staff_fixture()
    {scan, purchase} = posted_scan(staff, "10.00")

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/corrections")

    html =
      view
      |> form("#correct-purchase-#{purchase.id}",
        purchase_id: purchase.id,
        amount: "7.50",
        reason: "  "
      )
      |> render_submit()

    assert html =~ "Reason can&#39;t be blank"
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("10.00"))
    assert Audit.list_all(where: [action: "app.purchase_corrected"]) == []
  end

  test "excludes a page of a posted scan and includes it again", %{conn: conn, user: user} do
    staff = staff_fixture()
    {scan, _purchase} = posted_scan(staff, "10.00")
    page = hd(Scans.get_scan_with_pages!(scan.id).pages)

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/corrections")

    view
    |> form("#exclude-page-form",
      page_id: page.id,
      reason: "blank_page"
    )
    |> render_submit()

    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("0.00"))

    assert [log] = Audit.list_all(where: [action: "app.page_excluded"])
    assert log.actor_email == user.email
    assert log.params["reason"] == "blank_page"

    view
    |> element("#include-page-#{page.id}")
    |> render_click()

    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("10.00"))
  end

  test "opens the review screen on a page that still has work before it can be included", %{
    conn: conn
  } do
    start_supervised!(Chathams.Directory.InMemory)
    scan = ownerless_posted_scan()
    page = hd(Scans.get_scan_with_pages!(scan.id).pages)

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/corrections")

    {:ok, review, _html} =
      view
      |> element("#include-page-#{page.id}")
      |> render_click()
      |> follow_redirect(conn, "/admin/scans/#{scan.id}/review?page=1")

    assert render(review) =~ "Page 1 is still excluded."
    assert has_element?(review, "#include-items", "row 1")
    assert hd(Scans.get_scan_with_pages!(scan.id).pages).excluded_at
    assert Ledger.payments_for_scan(scan) == []
  end

  test "requires a note for an other exclusion", %{conn: conn} do
    staff = staff_fixture()
    {scan, _purchase} = posted_scan(staff, "10.00")
    page = hd(Scans.get_scan_with_pages!(scan.id).pages)

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}/corrections")

    html =
      view
      |> form("#exclude-page-form",
        page_id: page.id,
        reason: "other"
      )
      |> render_submit()

    assert html =~ "A note is required"
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("10.00"))
  end

  test "corrects a cash payment from the scan with a reason", %{conn: conn, user: user} do
    staff = staff_fixture()

    {scan, _purchase, payment} =
      Chathams.LedgerFixtures.posted_scan_with_cash(staff, "10.00", "4.00")

    {:ok, view, html} = live(conn, "/admin/scans/#{scan.id}/corrections")
    assert html =~ "Cash payments"
    assert html =~ "4.00"

    view
    |> form("#correct-payment-#{payment.id}",
      payment_id: payment.id,
      amount: "6.00",
      reason: "Misread cash box"
    )
    |> render_submit()

    assert [corrected] = Ledger.payments_for_scan(scan)
    assert Decimal.equal?(corrected.amount, Decimal.new("6.00"))
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("4.00"))

    assert [log] = Audit.list_all(where: [action: "app.payment_corrected"])
    assert log.actor_email == user.email
    assert log.params["reason"] == "Misread cash box"
  end

  test "links to corrections from a posted scan", %{conn: conn} do
    staff = staff_fixture()
    {scan, _purchase} = posted_scan(staff, "10.00")

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}")

    assert has_element?(
             view,
             ~s|#scan-corrections[href="/admin/scans/#{scan.id}/corrections"]|
           )
  end

  # A page with a row that has no staff member can only be posted while the
  # page is excluded, which is the state that makes an inclusion unsafe.
  defp ownerless_posted_scan do
    scan =
      Chathams.ScansFixtures.scan_fixture(%{
        collected_on: ~D[2026-11-01],
        status: "reading"
      })

    :ok =
      Scans.record_reading(scan, [
        %Chathams.Scan.PageRead{
          number: 1,
          status: :ok,
          image: <<137, 80, 78, 71, 1>>,
          width_px: 2480,
          height_px: 3508,
          dpi: 300,
          template: Chathams.Sheet.Template,
          template_version: 1,
          markers: [],
          rows: [
            %Chathams.Scan.RowRead{
              number: 1,
              kind: :printed,
              sid: "ZZZ9999",
              sid_source: :qr_code,
              cells: [],
              boxes: [
                %Chathams.Scan.BoxRead{
                  kind: :price_box,
                  number: 1,
                  amount: Decimal.new("2.00"),
                  characters: [%{char: "2", score: 0.99, x_px: 0}],
                  score: 0.99,
                  cuts: [],
                  crop: <<1, 2, 3>>
                }
              ]
            }
          ]
        }
      ])

    scan = Scans.get_scan_with_pages!(scan.id)
    {:ok, scan} = Ledger.ingest_scan(scan)
    page = hd(Scans.get_scan_with_pages!(scan.id).pages)
    {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)
    {:ok, posted} = Ledger.post_scan(scan)
    posted
  end

  defp log_in_admin(conn) do
    email = "admin-#{System.unique_integer([:positive])}@example.com"

    {:ok, user} =
      Blank.Accounts.register_user(%{email: email, password: "Str0ng!Passw0rd"})

    {:ok, user} =
      user
      |> Ecto.Changeset.change(roles: [:system_admin])
      |> Chathams.Repo.update()

    token = Blank.Accounts.generate_user_session_token(user)

    conn = Plug.Test.init_test_session(conn, %{"user_token" => token})
    {:ok, conn, user}
  end
end
