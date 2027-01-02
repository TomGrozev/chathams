defmodule ChathamsWeb.Admin.DirectoryLiveTest do
  # Not async: the in-memory Directory adapter is one named Agent shared by
  # every test, and the LiveView process shares the test's DB sandbox connection.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures
  import Chathams.DirectoryFixtures

  alias Chathams.Accounts
  alias Chathams.Accounts.Staff
  alias Chathams.Repo

  @path "/admin/directory"

  setup %{conn: conn} do
    start_supervised!(Chathams.Directory.InMemory)
    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  describe "the Directory import page" do
    test "searches the Directory by name or sid", %{conn: conn} do
      {:ok, view, _html} = live(conn, @path)

      entry_fixture(%{
        sid: "GRC0001",
        first_name: "Grace",
        last_name: "Hopper",
        email: "grace@example.com"
      })

      html = view |> form("#directory-search-form", %{query: "hopper"}) |> render_change()

      assert html =~ "Grace Hopper"
      assert has_element?(view, "#directory-result-GRC0001")
    end

    test "imports the selected results in one step", %{conn: conn} do
      {:ok, view, _html} = live(conn, @path)

      entry_fixture(%{
        sid: "ONE0001",
        first_name: "Ada",
        last_name: "Lovelace",
        email: "ada@example.com"
      })

      entry_fixture(%{
        sid: "TWO0002",
        first_name: "Grace",
        last_name: "Hopper",
        email: "grace@example.com"
      })

      view |> form("#directory-search-form", %{query: "e"}) |> render_change()

      view
      |> element("#directory-results-form")
      |> render_change(%{"sids" => ["ONE0001", "TWO0002"]})

      view |> element("#directory-import") |> render_click()

      assert %Staff{sid: "ONE0001", email: "ada@example.com", not_in_directory: false} =
               Accounts.get_staff!("ONE0001")

      assert %Staff{sid: "TWO0002", email: "grace@example.com"} = Accounts.get_staff!("TWO0002")
      assert Repo.aggregate(Staff, :count) == 2
      assert render(view) =~ "Imported 2 staff members"
    end

    test "links a hand-created staff member without a duplicate", %{conn: conn} do
      staff = staff_fixture(%{sid: "HND0001", first_name: "Hand", last_name: "Made", email: nil})
      assert staff.not_in_directory

      entry_fixture(%{
        sid: "HND0001",
        first_name: "From",
        last_name: "Directory",
        email: "from.directory@example.com"
      })

      {:ok, view, _html} = live(conn, @path)
      view |> form("#directory-search-form", %{query: "HND0001"}) |> render_change()
      view |> element("#directory-results-form") |> render_change(%{"sids" => ["HND0001"]})
      view |> element("#directory-import") |> render_click()

      linked = Accounts.get_staff!("HND0001")
      refute linked.not_in_directory
      assert linked.first_name == "From"
      assert linked.last_name == "Directory"
      assert linked.email == "from.directory@example.com"
      assert Repo.aggregate(Staff, :count) == 1
      assert render(view) =~ "Linked 1 existing staff record"
    end

    test "skips an sid that is already in the Directory", %{conn: conn} do
      staff = staff_fixture(%{sid: "SKP0001"})
      {:ok, _staff} = Accounts.update_staff(staff, %{not_in_directory: false})
      entry_fixture(%{sid: "SKP0001", first_name: "Changed"})

      {:ok, view, _html} = live(conn, @path)
      view |> form("#directory-search-form", %{query: "SKP0001"}) |> render_change()
      view |> element("#directory-results-form") |> render_change(%{"sids" => ["SKP0001"]})
      view |> element("#directory-import") |> render_click()

      assert Accounts.get_staff!("SKP0001").first_name == staff.first_name
      assert render(view) =~ "already in the Directory"
    end

    test "names the sids of entries that failed to import", %{conn: conn} do
      entry_fixture(%{sid: "BAD0001", first_name: nil, last_name: nil})

      {:ok, view, _html} = live(conn, @path)
      view |> form("#directory-search-form", %{query: "BAD0001"}) |> render_change()
      view |> element("#directory-results-form") |> render_change(%{"sids" => ["BAD0001"]})
      view |> element("#directory-import") |> render_click()

      summary = render(view)
      assert summary =~ "BAD0001"
      refute summary =~ "Some selected entries could not be imported"
      assert Repo.aggregate(Staff, :count) == 0
    end
  end

  describe "the staff pages" do
    test "mark a hand-created staff member as not in Directory", %{conn: conn} do
      staff = staff_fixture()

      {:ok, view, _html} = live(conn, "/admin/staff/#{staff.sid}")

      assert has_element?(view, "li", "Not in Directory")
    end

    test "link to the Directory import page", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/staff/")

      assert has_element?(view, "button", "Import from Directory")
    end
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
