defmodule ChathamsWeb.Admin.StaffLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Chathams.AccountsFixtures
  import Phoenix.LiveViewTest

  describe "the staff page" do
    test "lists an active staff member", %{conn: conn} do
      {:ok, conn, _user} = log_in_admin(conn)
      staff = staff_fixture(%{sid: "ACT0001"})

      {:ok, view, _html} = live(conn, "/admin/staff")
      html = render_async(view)

      assert html =~ staff.sid
    end

    test "the edit form shows the staff member whose edit link was clicked", %{conn: conn} do
      {:ok, conn, _user} = log_in_admin(conn)
      first = staff_fixture(%{first_name: "Alpha", last_name: "One"})
      second = staff_fixture(%{first_name: "Bravo", last_name: "Two"})

      {:ok, view, _html} = live(conn, "/admin/staff/#{first.sid}/edit")

      view
      |> form("form[phx-submit='save']", item_params: %{first_name: "Edited"})
      |> render_submit()

      render_async(view)
      view |> element("a[href='/admin/staff/#{second.sid}/edit']") |> render_click()

      assert has_element?(view, "input[name='item_params[first_name]'][value='Bravo']")
    end

    test "shows the deactivation date only for a deactivated staff member", %{conn: conn} do
      {:ok, conn, _user} = log_in_admin(conn)
      active = staff_fixture(%{sid: "ACT0002"})
      inactive = staff_fixture(%{sid: "DEA0001", deactivated_at: ~U[2026-12-01 02:00:00Z]})

      {:ok, view, _html} = live(conn, "/admin/staff")
      html = render_async(view)

      rows =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("tbody tr")
        |> Enum.map(&LazyHTML.text/1)

      assert Enum.find(rows, &(&1 =~ inactive.sid)) =~ "2026-12-01"
      refute Enum.find(rows, &(&1 =~ active.sid)) =~ ~r/\d{4}-\d{2}-\d{2}/
    end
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
