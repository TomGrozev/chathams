defmodule ChathamsWeb.Admin.ReportsAndHomeLiveTest do
  # Not async: the LiveViews share the test's DB sandbox connection.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures
  import Chathams.ClaimsFixtures
  import Chathams.LedgerFixtures
  import Chathams.ScansFixtures

  alias Chathams.Clock
  alias Chathams.Ledger
  alias Chathams.Repo
  alias Chathams.Settings

  setup %{conn: conn} do
    previous = Application.get_env(:chathams, Clock)

    on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:chathams, Clock)
        value -> Application.put_env(:chathams, Clock, value)
      end
    end)

    {:ok, conn, _user} = log_in_admin(conn)
    {:ok, conn: conn}
  end

  describe "the balances report" do
    test "shows every balance highest first and marks inactive staff and the limit", %{conn: conn} do
      reminder_limit("9.00")

      high = staff_fixture(%{first_name: "High"})
      low = staff_fixture(%{first_name: "Low"})
      inactive = staff_fixture(%{first_name: "Gone", deactivated_at: DateTime.utc_now()})

      posted_scan(high, "20.00")
      posted_scan(low, "5.00")
      posted_scan(inactive, "15.00")

      {:ok, view, _html} = live(conn, "/admin/reports/balances")

      assert has_element?(view, "#report-table tbody tr", "High")
      assert has_element?(view, "#report-table tbody tr", "Gone")
      assert has_element?(view, "#report-table tbody tr", "Low")

      assert page_rows(view) == [
               [high.sid, "High some last_name", "$20.00", "Yes", "Yes"],
               [inactive.sid, "Gone some last_name", "$15.00", "No", "No"],
               [low.sid, "Low some last_name", "$5.00", "Yes", "No"]
             ]
    end

    test "is as of the chosen date and can move to another date", %{conn: conn} do
      staff = staff_fixture()
      posted_scan(staff, "10.00", %{collected_on: ~D[2026-10-01]})
      posted_scan(staff, "5.00", %{collected_on: ~D[2026-11-01]})

      {:ok, view, _html} = live(conn, "/admin/reports/balances?as_of=2026-10-01")
      assert has_element?(view, "#report-table", "$10.00")
      refute has_element?(view, "#report-table", "$15.00")

      view
      |> form("#report-filter", filters: %{as_of: "2026-11-01"})
      |> render_change()

      assert has_element?(view, "#report-table", "$15.00")
    end

    test "defaults to the clock's today", %{conn: conn} do
      Application.put_env(:chathams, Clock, today: ~D[2026-10-15])
      staff = staff_fixture()
      posted_scan(staff, "10.00", %{collected_on: ~D[2026-11-01]})

      {:ok, view, _html} = live(conn, "/admin/reports/balances")

      assert has_element?(
               view,
               "#report-filter input[name='filters[as_of]'][value='2026-10-15']"
             )

      assert has_element?(view, "#report-empty")
      refute has_element?(view, "#report-table")
    end

    test "the CSV holds exactly the shown columns and rows", %{conn: conn} do
      reminder_limit("9.00")
      one = staff_fixture(%{first_name: "One"})
      two = staff_fixture(%{first_name: "Two", deactivated_at: DateTime.utc_now()})
      posted_scan(one, "20.00")
      posted_scan(two, "15.00")
      _zero = staff_fixture()

      {:ok, view, _html} = live(conn, "/admin/reports/balances?as_of=2026-11-05")

      csv = conn |> get("/admin/reports/balances/csv?as_of=2026-11-05") |> response(200)
      [headers | rows] = decode_csv(csv)

      assert headers == page_headers(view)
      assert rows == page_rows(view)
    end

    test "an excluded page drops out of the report", %{conn: conn} do
      staff = staff_fixture()
      {scan, _purchase} = posted_scan(staff, "10.00")
      page = hd(Chathams.Scans.get_scan_with_pages!(scan.id).pages)
      {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)

      {:ok, view, _html} = live(conn, "/admin/reports/balances")
      assert has_element?(view, "#report-empty")
      refute has_element?(view, "#report-table")
    end
  end

  describe "the collections report" do
    test "counts scans and purchases and totals each collection", %{conn: conn} do
      staff = staff_fixture()
      posted_scan(staff, "10.00", %{collected_on: ~D[2026-10-01]})
      posted_scan(staff, "5.00", %{collected_on: ~D[2026-11-01]})

      {:ok, view, _html} = live(conn, "/admin/reports/collections")

      assert page_rows(view) == [
               ["2026-11-01", "1", "1", "$5.00"],
               ["2026-10-01", "1", "1", "$10.00"]
             ]
    end

    test "filters on the collection date, both ends inclusive", %{conn: conn} do
      staff = staff_fixture()
      posted_scan(staff, "10.00", %{collected_on: ~D[2026-10-01]})
      posted_scan(staff, "5.00", %{collected_on: ~D[2026-11-01]})

      {:ok, view, _html} =
        live(conn, "/admin/reports/collections?from=2026-10-01&to=2026-10-01")

      assert page_rows(view) == [["2026-10-01", "1", "1", "$10.00"]]
    end
  end

  describe "the payments report" do
    test "shows payments totalled by method", %{conn: conn} do
      staff = staff_fixture()
      {:ok, _cash} = payment(staff, "5.00", "cash", ~D[2026-10-05])
      {:ok, _bank} = payment(staff, "3.00", "bank_transfer", ~D[2026-10-10])

      {:ok, view, _html} = live(conn, "/admin/reports/payments")

      assert page_rows(view) == [
               ["2026-10-05", staff.sid, "some first_name some last_name", "Cash", "$5.00"],
               [
                 "2026-10-10",
                 staff.sid,
                 "some first_name some last_name",
                 "Bank transfer",
                 "$3.00"
               ]
             ]

      assert has_element?(view, "#report-totals", "Cash")
      assert has_element?(view, "#report-totals", "$8.00")
    end

    test "shows each cash count against the cash paid since the previous count", %{conn: conn} do
      staff = staff_fixture()
      {:ok, _first} = payment(staff, "5.00", "cash", ~D[2026-10-05])
      {:ok, _second} = payment(staff, "2.00", "cash", ~D[2026-11-02])
      {:ok, _count} = Ledger.record_cash_count(%{counted_on: ~D[2026-10-06], amount: "4.00"})
      {:ok, _count} = Ledger.record_cash_count(%{counted_on: ~D[2026-11-03], amount: "6.00"})

      {:ok, view, _html} = live(conn, "/admin/reports/payments")

      assert has_element?(view, "#cash-count-table", "2026-10-06")
      assert has_element?(view, "#cash-count-table", "−$1.00")
      assert has_element?(view, "#cash-count-table", "$4.00")
    end

    test "the CSV holds exactly the shown payments", %{conn: conn} do
      staff = staff_fixture()
      {:ok, _cash} = payment(staff, "5.00", "cash", ~D[2026-10-05])
      {:ok, _bank} = payment(staff, "3.00", "bank_transfer", ~D[2026-10-10])

      {:ok, view, _html} = live(conn, "/admin/reports/payments")

      csv = conn |> get("/admin/reports/payments/csv") |> response(200)
      [headers | rows] = decode_csv(csv)

      assert headers == page_headers(view)
      assert rows == page_rows(view)
    end

    test "the CSV holds the cash counts the page shows too", %{conn: conn} do
      staff = staff_fixture()
      {:ok, _cash} = payment(staff, "5.00", "cash", ~D[2026-10-05])
      {:ok, _count} = Ledger.record_cash_count(%{counted_on: ~D[2026-10-06], amount: "4.00"})

      {:ok, view, _html} = live(conn, "/admin/reports/payments")

      csv = conn |> get("/admin/reports/payments/csv") |> response(200)
      [headers | rows] = decode_csv(csv)
      {payment_rows, cash_section} = Enum.split(rows, length(page_rows(view)))

      assert headers == page_headers(view)
      assert payment_rows == page_rows(view)
      assert [["Cash counts"] | cash] = cash_section
      assert [cash_headers | cash_rows] = cash
      assert cash_headers == table_headers(view, "#cash-count-table")
      assert cash_rows == table_rows(view, "#cash-count-table")
    end
  end

  describe "the adjustments report" do
    test "writes a credit as Credit, never as a negative amount", %{conn: conn} do
      staff = staff_fixture()
      {:ok, _plus} = adjustment(staff, "10.00", ~D[2026-10-01], "Cash missing")
      {:ok, _minus} = adjustment(staff, "-2.00", ~D[2026-10-02], "Overpaid")

      {:ok, view, _html} = live(conn, "/admin/reports/adjustments")

      assert page_rows(view) == [
               [
                 "2026-10-02",
                 staff.sid,
                 "some first_name some last_name",
                 "Credit $2.00",
                 "Overpaid"
               ],
               [
                 "2026-10-01",
                 staff.sid,
                 "some first_name some last_name",
                 "$10.00",
                 "Cash missing"
               ]
             ]

      assert has_element?(view, "#report-table", "Credit $2.00")
      refute has_element?(view, "#report-table", "-$2.00")
      assert has_element?(view, "#report-totals", "$8.00")
    end

    test "the CSV holds exactly the shown adjustments", %{conn: conn} do
      staff = staff_fixture()
      {:ok, _minus} = adjustment(staff, "-2.00", ~D[2026-10-02], "Overpaid")

      {:ok, view, _html} = live(conn, "/admin/reports/adjustments")

      csv = conn |> get("/admin/reports/adjustments/csv") |> response(200)
      [headers | rows] = decode_csv(csv)

      assert headers == page_headers(view)
      assert rows == page_rows(view)
    end
  end

  describe "the home page" do
    test "shows what needs work, each linked to its page", %{conn: conn} do
      reminder_limit("9.00")

      high = staff_fixture()
      low = staff_fixture()
      inactive = staff_fixture(%{deactivated_at: DateTime.utc_now()})
      credit = staff_fixture()

      posted_scan(high, "20.00")
      posted_scan(low, "5.00")
      posted_scan(inactive, "15.00")
      {:ok, _payment} = payment(credit, "2.00", "bank_transfer", ~D[2026-11-02])

      _in_review = scan_fixture(%{status: "in_review", uploaded_at: DateTime.utc_now()})
      _pending = claim_fixture(high)

      {:ok, view, _html} = live(conn, "/admin/home")

      assert has_element?(view, "#total-owed", "$40.00")
      assert has_element?(view, "#above-limit", "1")
      assert has_element?(view, "#scans-in-review", "1")
      assert has_element?(view, "#pending-claims", "1")

      assert href(view, "#total-owed") == "/admin/reports/balances"
      assert href(view, "#above-limit") == "/admin/reports/balances"
      assert href(view, "#scans-in-review") == "/admin/scans"
      assert href(view, "#pending-claims") == "/admin/payment-claims"
    end

    test "counts the same above-limit rows the balances report marks", %{conn: conn} do
      reminder_limit("9.00")

      high = staff_fixture()
      claimed = staff_fixture()
      inactive = staff_fixture(%{deactivated_at: DateTime.utc_now()})

      posted_scan(high, "20.00")
      posted_scan(claimed, "20.00")
      posted_scan(inactive, "30.00")
      _pending = claim_fixture(claimed, %{amount: "15.00"})

      {:ok, home, _html} = live(conn, "/admin/home")
      assert has_element?(home, "#above-limit", "1")

      {:ok, report, _html} = live(conn, "/admin/reports/balances?as_of=2026-11-05")
      marked = report |> page_rows() |> Enum.count(&(List.last(&1) == "Yes"))

      assert marked == 1
    end

    test "links to the ledger sheet print page", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/home")

      assert {:ok, _print, html} =
               view |> element("#home-print-sheets") |> render_click() |> follow_redirect(conn)

      assert html =~ "Print ledger sheets"
    end

    test "is the admin landing page", %{conn: conn} do
      assert conn |> get("/admin") |> redirected_to() == "/admin/home"
    end
  end

  describe "access" do
    test "a Blank admin role opens the admin pages" do
      {:ok, conn, _user} = log_in_with_roles(build_conn(), [:admin])

      assert {:ok, view, _html} = live(conn, "/admin/home")
      assert has_element?(view, "#total-owed")
    end

    test "a member cannot open the admin home" do
      {:ok, conn, _user} = log_in_with_roles(build_conn(), [:member])

      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/admin/home")
    end

    test "an admin role does not make a person staff" do
      {:ok, conn, _user} = log_in_with_roles(build_conn(), [:admin])

      assert {:error, {:redirect, %{to: "/not-staff"}}} = live(conn, "/")
    end
  end

  describe "the staff statement" do
    test "the admin sees one staff member's collections and running balance", %{conn: conn} do
      staff = staff_fixture(%{first_name: "Stat", last_name: "Ment"})
      posted_scan(staff, "10.00", %{collected_on: ~D[2026-10-01]})
      posted_scan(staff, "5.00", %{collected_on: ~D[2026-11-01]})
      {:ok, _payment} = payment(staff, "2.00", "bank_transfer", ~D[2026-11-02])

      {:ok, view, _html} = live(conn, "/admin/statements/#{staff.sid}")

      assert has_element?(view, "#admin-statement-2026-10-01", "Balance after")
      assert has_element?(view, "#admin-statement-2026-11-01", "Balance after")
      assert has_element?(view, "#admin-statement-open", "Balance now")
      assert has_element?(view, "#admin-statement-open", "Bank transfer")
      assert has_element?(view, "#statement-balance", "$13.00")
    end

    test "a staff member sees the same statement on the portal", %{conn: conn} do
      staff = staff_fixture()
      posted_scan(staff, "10.00", %{collected_on: ~D[2026-10-01]})
      {:ok, _payment} = payment(staff, "2.00", "bank_transfer", ~D[2026-10-02])

      {:ok, view, _html} = live(log_in_staff(conn, staff), ~p"/statement")

      assert has_element?(view, "#statement-2026-10-01", "Balance after")
      assert has_element?(view, "#statement-open", "Bank transfer")
      assert has_element?(view, "#statement-balance", "$8.00")
    end
  end

  defp page_headers(view), do: table_headers(view, "#report-table")
  defp page_rows(view), do: table_rows(view, "#report-table")

  defp table_headers(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#{selector} thead th")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  defp table_rows(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#{selector} tbody tr")
    |> Enum.map(fn tr ->
      tr
      |> LazyHTML.query("td")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
    end)
  end

  defp decode_csv(csv) do
    csv
    |> String.splitter("\n", trim: true)
    |> CSV.decode()
    |> Enum.map(fn {:ok, row} -> row end)
  end

  defp href(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("href")
    |> List.first()
  end

  defp reminder_limit(amount) do
    Settings.ensure_exists!()
    |> Ecto.Changeset.change(reminder_limit: Decimal.new(amount))
    |> Repo.update!()
  end

  defp payment(staff, amount, method, received_on) do
    Ledger.record_payment(%{
      staff_sid: staff.sid,
      amount: amount,
      method: method,
      received_on: received_on
    })
  end

  defp adjustment(staff, amount, entry_date, reason) do
    Ledger.record_adjustment(%{
      staff_sid: staff.sid,
      amount: amount,
      reason: reason,
      entry_date: entry_date
    })
  end

  defp log_in_admin(conn), do: log_in_with_roles(conn, [:system_admin])

  defp log_in_with_roles(conn, roles) do
    email = "person-#{System.unique_integer([:positive])}@example.com"

    {:ok, user} =
      Blank.Accounts.register_user(%{email: email, password: "Str0ng!Passw0rd"})

    {:ok, user} =
      user
      |> Ecto.Changeset.change(roles: roles)
      |> Repo.update()

    token = Blank.Accounts.generate_user_session_token(user)

    conn = Plug.Test.init_test_session(conn, %{"user_token" => token})
    {:ok, conn, user}
  end

  defp log_in_staff(conn, staff) do
    n = System.unique_integer([:positive])

    {:ok, user} =
      Blank.Accounts.create_ueberauth_user(%{
        email: "person-#{n}@example.com",
        name: "Person #{n}",
        provider: "adfs",
        external_uid: staff.sid,
        external_id: staff.sid
      })

    {:ok, user} = user |> Ecto.Changeset.change(roles: [:member]) |> Repo.update()
    token = Blank.Accounts.generate_user_session_token(user)
    Plug.Test.init_test_session(conn, %{"user_token" => token})
  end
end
