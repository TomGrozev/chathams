defmodule ChathamsWeb.Admin.ReportsControllerTest do
  # Not async: the tests share the test's DB sandbox connection.
  use ChathamsWeb.ConnCase, async: false

  import Chathams.AccountsFixtures

  alias Chathams.Repo

  test "redirects a staff member away from a report download", %{conn: conn} do
    staff = staff_fixture()

    conn = log_in_staff(conn, staff) |> get("/admin/reports/balances/csv")

    assert redirected_to(conn) == "/"
  end

  test "answers 404 for a report that does not exist", %{conn: conn} do
    conn = conn |> log_in_admin() |> get("/admin/reports/unknown/csv")

    assert response(conn, 404) == "Unknown report"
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
    Plug.Test.init_test_session(conn, %{"user_token" => token})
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
