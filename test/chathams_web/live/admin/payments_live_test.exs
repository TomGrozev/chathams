defmodule ChathamsWeb.Admin.PaymentsLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures
  import Chathams.ClaimsFixtures

  alias Blank.Audit
  alias Chathams.Claims
  alias Chathams.Ledger

  setup %{conn: conn} do
    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  test "records a cash payment and shows it in the list", %{conn: conn, user: user} do
    staff = staff_fixture()

    {:ok, view, _html} = live(conn, "/admin/payments/new")

    view
    |> form("#payment-form",
      item_params: %{
        staff_sid: staff.sid,
        amount: "12.50",
        method: "cash",
        received_on: "2026-11-02"
      }
    )
    |> render_submit()

    assert [payment] = Ledger.list_payments()
    assert payment.staff_sid == staff.sid
    assert payment.method == "cash"
    assert payment.received_on == ~D[2026-11-02]
    assert Decimal.equal?(payment.amount, Decimal.new("12.50"))
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-12.50"))

    {:ok, index, _html} = live(conn, "/admin/payments")
    assert render_async(index) =~ "12.50"

    assert [log] = Audit.list_all(where: [action: "app.payment_recorded"])
    assert log.actor_email == user.email
    assert log.params["payment_id"] == payment.id
  end

  test "records a bank transfer", %{conn: conn} do
    staff = staff_fixture()

    {:ok, view, _html} = live(conn, "/admin/payments/new")

    view
    |> form("#payment-form",
      item_params: %{
        staff_sid: staff.sid,
        amount: "5.00",
        method: "bank_transfer",
        received_on: "2026-11-03"
      }
    )
    |> render_submit()

    assert [payment] = Ledger.list_payments()
    assert payment.method == "bank_transfer"
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-5.00"))
  end

  test "does not record a payment while a pending claim is unanswered, for cash and bank transfer",
       %{conn: conn} do
    for method <- ["cash", "bank_transfer"] do
      staff = staff_fixture()
      claim = claim_fixture(staff, %{amount: "12.50", paid_on: ~D[2026-11-03]})

      {:ok, view, _html} = live(conn, "/admin/payments/new")

      html =
        view
        |> form("#payment-form",
          item_params: %{
            staff_sid: staff.sid,
            amount: "12.50",
            method: method,
            received_on: "2026-11-05"
          }
        )
        |> render_submit()

      assert Ledger.list_payments() == []
      assert Claims.get_claim!(claim.id).status == "pending"
      assert html =~ "claim-offer"
    end
  end

  test "records a separate payment when the admin says the claim is separate", %{conn: conn} do
    staff = staff_fixture()
    claim = claim_fixture(staff, %{amount: "12.50", paid_on: ~D[2026-11-03]})

    {:ok, view, _html} = live(conn, "/admin/payments/new")

    view
    |> form("#payment-form",
      item_params: %{
        staff_sid: staff.sid,
        amount: "12.50",
        method: "cash",
        received_on: "2026-11-05"
      }
    )
    |> render_submit()

    view |> element("#record-separate") |> render_click()

    assert [payment] = Ledger.list_payments()
    assert payment.method == "cash"
    assert Claims.get_claim!(claim.id).status == "pending"
  end

  test "settles the pending claim with the payment the admin confirmed", %{conn: conn} do
    staff = staff_fixture()
    claim = claim_fixture(staff, %{amount: "12.50", paid_on: ~D[2026-11-03]})

    {:ok, view, _html} = live(conn, "/admin/payments/new")

    view
    |> form("#payment-form",
      item_params: %{
        staff_sid: staff.sid,
        amount: "10.00",
        method: "bank_transfer",
        received_on: "2026-11-05"
      }
    )
    |> render_submit()

    view
    |> element("#claim-offer-#{claim.id} button[phx-click='confirm_claim']")
    |> render_click()

    assert [payment] = Ledger.list_payments()
    assert payment.payment_claim_id == claim.id
    assert payment.received_on == ~D[2026-11-05]
    assert Decimal.equal?(payment.amount, Decimal.new("10.00"))
    assert Claims.get_claim!(claim.id).status == "confirmed"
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
