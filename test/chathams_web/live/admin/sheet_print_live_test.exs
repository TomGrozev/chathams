defmodule ChathamsWeb.Admin.SheetPrintLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read through the
  # same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Chathams.Accounts
  alias Chathams.AccountsFixtures
  alias Chathams.Repo
  alias Chathams.Settings

  @print_path "/admin/sheets/print"

  setup %{conn: conn} do
    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  test "shows one page per eight staff plus the requested blank sheets", %{conn: conn} do
    for n <- 1..9 do
      AccountsFixtures.staff_fixture(%{
        first_name: "First#{n}",
        last_name: "Last#{n}",
        sid: "SHT#{String.pad_leading(Integer.to_string(n), 4, "0")}"
      })
    end

    {:ok, view, html} = live(conn, @print_path)

    assert page_count(html) == 2

    html =
      view
      |> form("#sheet-print-form", print: %{extra_blank_sheets: 2})
      |> render_change()

    assert page_count(html) == 4
  end

  test "an extra blank sheet count outside 0 to 50 is refused and cannot be printed", %{
    conn: conn
  } do
    AccountsFixtures.staff_fixture()
    {:ok, view, _html} = live(conn, @print_path)

    for count <- ["51", "-1", "two", "1.5", ""] do
      change_extra(view, "3")
      html = change_extra(view, count)

      assert has_element?(view, "#sheet-print-form", "must be a whole number from 0 to 50")
      assert has_element?(view, "#print-sheets[disabled]")
      assert has_element?(view, ~S|#sheet-print > .ledger-preview.print\:hidden|)
      assert page_count(html) == 4
    end

    for {count, pages} <- [{"0", 1}, {"50", 51}] do
      html = change_extra(view, count)

      refute has_element?(view, "#sheet-print-form", "must be a whole number from 0 to 50")
      refute has_element?(view, "#print-sheets[disabled]")
      refute has_element?(view, ~S|#sheet-print > .ledger-preview.print\:hidden|)
      assert page_count(html) == pages
    end
  end

  test "pressing Enter in the extra blank sheets field keeps the count", %{conn: conn} do
    AccountsFixtures.staff_fixture()
    {:ok, view, _html} = live(conn, @print_path)

    change_extra(view, "3")

    html =
      view
      |> form("#sheet-print-form", print: %{extra_blank_sheets: "3"})
      |> render_submit()

    assert page_count(html) == 4
    assert has_element?(view, ~S|#print_extra_blank_sheets[value="3"]|)
  end

  test "a Print click that arrives with a refused count does not print", %{conn: conn} do
    {:ok, view, _html} = live(conn, @print_path)

    change_extra(view, "51")
    render_click(view, "print")

    refute_push_event(view, "print", %{})
  end

  test "Print asks the browser to print", %{conn: conn} do
    {:ok, view, _html} = live(conn, @print_path)

    assert has_element?(view, "#sheet-print[phx-hook$='.PrintSheet']")

    view |> element("#print-sheets") |> render_click()
    assert_push_event(view, "print", %{})
  end

  test "only the ledger sheets reach the paper", %{conn: conn} do
    AccountsFixtures.staff_fixture()
    page = conn |> get(@print_path) |> html_response(200) |> LazyHTML.from_document()

    assert Enum.empty?(LazyHTML.query(page, "nav"))
    assert Enum.count(LazyHTML.query(page, "#sheet-print > :not(.print\\:hidden)")) == 1
    assert Enum.count(LazyHTML.query(page, "#sheet-print > .ledger-preview .ledger-page")) == 1
  end

  test "the way back to the admin pages stays off the paper", %{conn: conn} do
    {:ok, view, _html} = live(conn, @print_path)

    assert has_element?(view, ~S|#sheet-print > .print\:hidden a[href="/admin/home"]|)
  end

  test "prints each staff row with its sid QR code and blank rows with seven sid cells", %{
    conn: conn
  } do
    AccountsFixtures.staff_fixture(%{first_name: "Ada", last_name: "Lovelace", sid: "ABC1234"})

    {:ok, view, _html} = live(conn, @print_path)
    html = render(view)

    assert html =~ ~s(data-sid="ABC1234")
    assert Regex.scan(~r/data-kind="qr_code"/, html) |> length() == 1
    assert Regex.scan(~r/data-kind="sid_cell"/, html) |> length() == 49
  end

  test "prints the sheet text from settings", %{conn: conn} do
    AccountsFixtures.staff_fixture()

    Settings.ensure_exists!()
    |> Ecto.Changeset.change(sheet_title: "Shop ledger")
    |> Repo.update!()

    {:ok, view, _html} = live(conn, @print_path)

    assert render(view) =~ "Shop ledger"
  end

  test "orders the printed rows by last name", %{conn: conn} do
    AccountsFixtures.staff_fixture(%{first_name: "Zoe", last_name: "Adams", sid: "ORD0001"})
    AccountsFixtures.staff_fixture(%{first_name: "Ada", last_name: "Baker", sid: "ORD0002"})

    {:ok, view, _html} = live(conn, @print_path)
    html = render(view)

    assert position(html, "ORD0001") < position(html, "ORD0002")
    assert Accounts.list_staff() |> Enum.map(& &1.last_name) == ["Adams", "Baker"]
  end

  defp change_extra(view, count) do
    view |> form("#sheet-print-form", print: %{extra_blank_sheets: count}) |> render_change()
  end

  defp page_count(html), do: Regex.scan(~r/data-page/, html) |> length()

  defp position(html, text) do
    {index, _length} = :binary.match(html, text)
    index
  end

  defp log_in_admin(conn) do
    email = "admin-#{System.unique_integer([:positive])}@example.com"

    {:ok, user} =
      Blank.Accounts.register_user(%{email: email, password: "Str0ng!Passw0rd"})

    {:ok, user} =
      user
      |> Ecto.Changeset.change(roles: [:system_admin])
      |> Repo.update()

    token = Blank.Accounts.generate_user_session_token(user)

    conn = Plug.Test.init_test_session(conn, %{"user_token" => token})
    {:ok, conn, user}
  end
end
