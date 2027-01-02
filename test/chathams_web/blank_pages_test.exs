defmodule ChathamsWeb.BlankPagesTest do
  # Not async: the audit LiveView shares the test's DB sandbox connection.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Blank.Audit
  alias Blank.Audit.AuditLog
  alias Chathams.Repo

  describe "the sign-in page" do
    test "names the app instead of Blank", %{conn: conn} do
      html = conn |> get("/auth/log_in") |> html_response(200)

      assert html =~ "Sign in to Chathams"
      refute html =~ "Blank admin"
    end
  end

  describe "the audit page" do
    test "renders an app.scan_posted entry", %{conn: conn} do
      Audit.log!(AuditLog.system(), "app.scan_posted", %{scan_id: 1})

      {:ok, conn} = log_in_admin(conn)
      {:ok, view, _html} = live(conn, "/admin/audit")

      assert render_async(view) =~ "app.scan_posted"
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
    {:ok, conn}
  end
end
