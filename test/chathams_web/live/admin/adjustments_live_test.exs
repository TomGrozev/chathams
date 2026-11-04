defmodule ChathamsWeb.Admin.AdjustmentsLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures

  alias Blank.Audit
  alias Chathams.Clock
  alias Chathams.Ledger

  setup %{conn: conn} do
    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  test "records a signed adjustment with a reason", %{conn: conn, user: user} do
    staff = staff_fixture()

    {:ok, view, _html} = live(conn, "/admin/adjustments/new")

    view
    |> form("#adjustment-form",
      item_params: %{staff_sid: staff.sid, amount: "-8.00", reason: "Write off"}
    )
    |> render_submit()

    assert [adjustment] = Ledger.list_adjustments()
    assert adjustment.reason == "Write off"
    assert adjustment.entry_date == Clock.today()
    assert Decimal.equal?(adjustment.amount, Decimal.new("-8.00"))
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-8.00"))

    {:ok, index, _html} = live(conn, "/admin/adjustments")
    assert render_async(index) =~ "Write off"

    assert [log] = Audit.list_all(where: [action: "app.adjustment_recorded"])
    assert log.actor_email == user.email
    assert log.params["reason"] == "Write off"
  end

  test "shows an error and records nothing without a reason", %{conn: conn} do
    staff = staff_fixture()

    {:ok, view, _html} = live(conn, "/admin/adjustments/new")

    html =
      view
      |> form("#adjustment-form",
        item_params: %{staff_sid: staff.sid, amount: "2.00", reason: "  "}
      )
      |> render_submit()

    assert html =~ "Reason can&#39;t be blank"
    assert Ledger.list_adjustments() == []
    assert Ledger.balances() == %{}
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
