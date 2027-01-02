defmodule ChathamsWeb.Admin.ScanLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  use Oban.Testing, repo: Chathams.Repo

  import Phoenix.LiveViewTest
  import Chathams.ScansFixtures

  alias Chathams.Clock
  alias Chathams.Scans
  alias Chathams.Scans.ReadWorker
  alias Chathams.Storage

  setup %{conn: conn} do
    start_supervised!(Chathams.Directory.InMemory)
    previous = Application.get_env(:chathams, Clock)

    on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:chathams, Clock)
        value -> Application.put_env(:chathams, Clock, value)
      end
    end)

    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  test "defaults the collection date to the clock's today", %{conn: conn} do
    Application.put_env(:chathams, Clock, today: ~D[2030-01-15])

    {:ok, view, _html} = live(conn, "/admin/scans")

    assert has_element?(view, "input#scan-collected-on[value='2030-01-15']")
  end

  test "uploads a PDF and shows the scan reading", %{conn: conn} do
    pdf = "%PDF-1.4 live upload"

    {:ok, view, _html} = live(conn, "/admin/scans")

    view
    |> file_input("#scan-upload-form", :pdf, [%{name: "week-1.pdf", content: pdf}])
    |> render_upload("week-1.pdf")

    view
    |> form("#scan-upload-form", %{scan: %{collected_on: "2026-11-02"}})
    |> render_submit()

    assert [scan] = Scans.list_scans()
    assert scan.status == "reading"
    assert scan.original_file_name == "week-1.pdf"
    assert scan.collected_on == ~D[2026-11-02]
    assert {:ok, ^pdf} = Storage.get(Scans.pdf_key(scan))
    assert_enqueued(worker: ReadWorker, args: %{scan_id: scan.id})

    assert has_element?(view, "#scan-status-#{scan.id}", "Reading")
    assert has_element?(view, "#scan-reading-#{scan.id}")
  end

  test "blocks an identical file and links to the existing scan", %{conn: conn} do
    pdf = "%PDF-1.4 duplicate live"
    existing = upload_fixture(%{pdf: pdf})

    {:ok, view, _html} = live(conn, "/admin/scans")

    view
    |> file_input("#scan-upload-form", :pdf, [%{name: "copy.pdf", content: pdf}])
    |> render_upload("copy.pdf")

    view
    |> form("#scan-upload-form", %{scan: %{collected_on: "2026-11-02"}})
    |> render_submit()

    assert has_element?(view, "#scan-duplicate")
    assert has_element?(view, ~s|#scan-duplicate-link[href="/admin/scans/#{existing.id}"]|)
    assert length(Scans.list_scans()) == 1
  end

  test "warns when the collection date is earlier than the latest posted collection", %{
    conn: conn
  } do
    scan_fixture(%{status: "posted", collected_on: ~D[2026-11-01], posted_at: DateTime.utc_now()})

    {:ok, view, _html} = live(conn, "/admin/scans")

    view
    |> file_input("#scan-upload-form", :pdf, [%{name: "old.pdf", content: "%PDF old"}])
    |> render_upload("old.pdf")

    view
    |> form("#scan-upload-form", %{scan: %{collected_on: "2026-10-01"}})
    |> render_submit()

    assert has_element?(view, "#scan-collection-warning", "earlier than the latest posted")
    assert has_element?(view, "#scan-collection-warning", "2026-11-01")
  end

  test "lists every scan state", %{conn: conn} do
    reading = scan_fixture(%{status: "reading"})
    review = scan_fixture(%{status: "in_review"})
    posted = scan_fixture(%{status: "posted", posted_at: DateTime.utc_now()})
    expired = scan_fixture(%{status: "expired", files_expired_at: DateTime.utc_now()})
    failed = scan_fixture(%{status: "failed", read_error: "Reading failed: bad pdf"})

    {:ok, view, _html} = live(conn, "/admin/scans")

    assert has_element?(view, "#scan-status-#{reading.id}", "Reading")
    assert has_element?(view, "#scan-status-#{review.id}", "In review")
    assert has_element?(view, "#scan-status-#{posted.id}", "Posted")
    assert has_element?(view, "#scan-status-#{expired.id}", "Expired")
    assert has_element?(view, "#scan-status-#{failed.id}", "Reading failed")
    assert has_element?(view, "#scan-failure-#{failed.id}", "bad pdf")
  end

  test "an expired scan says its files were deleted and the records stay", %{conn: conn} do
    expired =
      scan_fixture(%{status: "expired", files_expired_at: ~U[2026-10-01 12:00:00Z]})

    {:ok, view, _html} = live(conn, "/admin/scans/#{expired.id}")

    assert has_element?(view, "#scan-expired", "files were deleted on 2026-10-01")
    assert has_element?(view, "#scan-expired", "records and balances stay")
    assert has_element?(view, "#scan-status-#{expired.id}", "Expired")
  end

  test "a scan in review links to its review screen", %{conn: conn} do
    review = scan_fixture(%{status: "in_review"})

    {:ok, view, _html} = live(conn, "/admin/scans/#{review.id}")

    assert has_element?(view, "#scan-review-link[href='/admin/scans/#{review.id}/review']")
  end

  test "a posted scan links to its review screen, and a reading one does not", %{conn: conn} do
    for status <- ["posted", "expired"] do
      scan = scan_fixture(%{status: status, posted_at: DateTime.utc_now()})
      {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}")

      assert has_element?(
               view,
               "#scan-posted-pages[href='/admin/scans/#{scan.id}/review']",
               "View pages or include an excluded page"
             )
    end

    reading = scan_fixture(%{status: "reading"})
    {:ok, view, _html} = live(conn, "/admin/scans/#{reading.id}")
    refute has_element?(view, "a[href$='/review']")
  end

  test "a failed reading shows Retry and Delete; retry moves it back to reading", %{conn: conn} do
    failed = scan_fixture(%{status: "failed", read_error: "Reading failed: bad pdf"})

    {:ok, view, _html} = live(conn, "/admin/scans/#{failed.id}")

    assert has_element?(view, "#scan-failure", "bad pdf")
    assert has_element?(view, "#scan-retry")
    assert has_element?(view, "#scan-delete")

    view |> element("#scan-retry") |> render_click()

    assert Scans.get_scan!(failed.id).status == "reading"
    assert_enqueued(worker: ReadWorker, args: %{scan_id: failed.id})
    assert has_element?(view, "#scan-status-#{failed.id}", "Reading")
  end

  test "a reading scan with no live job shows Retry and retries", %{conn: conn} do
    scan = scan_fixture(%{status: "reading"})

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}")

    assert has_element?(view, "#scan-retry")

    view |> element("#scan-retry") |> render_click()

    assert Scans.get_scan!(scan.id).status == "reading"
    assert_enqueued(worker: ReadWorker, args: %{scan_id: scan.id})
  end

  test "a reading scan with a live job hides Retry", %{conn: conn} do
    scan = scan_fixture(%{status: "reading"})
    {:ok, _job} = ReadWorker.new(%{"scan_id" => scan.id}) |> Oban.insert()

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}")
    refute has_element?(view, "#scan-retry")

    {:ok, list, _html} = live(conn, "/admin/scans")
    refute has_element?(list, "#scan-retry-#{scan.id}")
  end

  test "deletes an unposted scan with its records and files", %{conn: conn} do
    scan = upload_fixture()
    perform_job(ReadWorker, %{"scan_id" => scan.id})
    scan = Scans.get_scan_with_pages!(scan.id)
    page = hd(scan.pages)
    box = page.read["rows"] |> hd() |> Map.fetch!("boxes") |> hd()
    image_key = page.image_key
    box_key = box["crop_key"]

    {:ok, view, _html} = live(conn, "/admin/scans/#{scan.id}")

    view |> element("#scan-delete") |> render_click()

    assert Scans.get_scan(scan.id) == nil
    assert {:error, :not_found} = Storage.get(image_key)
    assert {:error, :not_found} = Storage.get(box_key)
    assert {:error, :not_found} = Storage.get(Scans.pdf_key(scan))
    assert_redirect(view, "/admin/scans")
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
