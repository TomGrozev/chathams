defmodule ChathamsWeb.Admin.CashCountsLiveTest do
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

  test "records a cash count without changing a balance", %{conn: conn, user: user} do
    staff = staff_fixture()

    {:ok, view, _html} = live(conn, "/admin/cash-counts/new")

    view
    |> form("#cashcount-form", item_params: %{amount: "120.00"})
    |> render_submit()

    assert [cash_count] = Ledger.list_cash_counts()
    assert cash_count.counted_on == Clock.today()
    assert Decimal.equal?(cash_count.amount, Decimal.new("120.00"))
    assert Ledger.balances() == %{}
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("0.00"))

    {:ok, index, _html} = live(conn, "/admin/cash-counts")
    assert render_async(index) =~ "120.00"

    assert [log] = Audit.list_all(where: [action: "app.cash_count_recorded"])
    assert log.actor_email == user.email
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
