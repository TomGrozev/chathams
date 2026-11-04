defmodule ChathamsWeb.Admin.PaymentClaimsLiveTest do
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

  test "lists and shows a pending claim", %{conn: conn} do
    staff = staff_fixture()
    claim = claim_fixture(staff, %{amount: "12.50", note: "Rent share"})

    {:ok, index, _html} = live(conn, "/admin/payment-claims")
    render_async(index)
    assert has_element?(index, "#items-#{claim.id}", claim.staff_sid)

    {:ok, view, _html} = live(conn, "/admin/payment-claims/#{claim.id}")
    assert has_element?(view, "#claim-decision")
    assert has_element?(view, "#claim-confirm-form")
    assert has_element?(view, "#claim-reject-form")
  end

  test "confirms with a corrected amount and date, and writes the payment", %{
    conn: conn,
    user: user
  } do
    staff = staff_fixture()
    claim = claim_fixture(staff, %{amount: "12.50", paid_on: ~D[2026-11-03]})
    {:ok, view, _html} = live(conn, "/admin/payment-claims/#{claim.id}")

    view
    |> form("#claim-confirm-form", claim: %{amount: "10.00", received_on: "2026-11-05"})
    |> render_submit()

    assert Claims.get_claim!(claim.id).status == "confirmed"
    assert [payment] = Ledger.list_payments()
    assert payment.payment_claim_id == claim.id
    assert Decimal.equal?(payment.amount, Decimal.new("10.00"))
    assert payment.received_on == ~D[2026-11-05]
    assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-10.00"))

    assert [log] = Audit.list_all(where: [action: "app.payment_claim_confirmed"])
    assert log.actor_email == user.email
    assert log.params["claim_id"] == claim.id
  end

  test "rejects only with a reason, which the staff member sees", %{conn: conn} do
    staff = staff_fixture()
    claim = claim_fixture(staff)
    {:ok, view, _html} = live(conn, "/admin/payment-claims/#{claim.id}")

    view
    |> form("#claim-reject-form", claim: %{rejection_reason: "  "})
    |> render_submit()

    assert Claims.get_claim!(claim.id).status == "pending"
    assert has_element?(view, "#flash-error", "Rejection reason")

    view
    |> form("#claim-reject-form", claim: %{rejection_reason: "No reference on the transfer"})
    |> render_submit()

    rejected = Claims.get_claim!(claim.id)
    assert rejected.status == "rejected"
    assert rejected.rejection_reason == "No reference on the transfer"
    refute has_element?(view, "#claim-reject-form")
  end

  test "refuses to edit a claim", %{conn: conn} do
    staff = staff_fixture()
    claim = claim_fixture(staff)

    {:ok, view, _html} = live(conn, "/admin/payment-claims/#{claim.id}/edit")
    assert has_element?(view, "#claim-not-editable")
    refute has_element?(view, "#claim-form")
  end

  test "offers to confirm a pending claim when a bank transfer is recorded by hand", %{
    conn: conn
  } do
    staff = staff_fixture()
    claim = claim_fixture(staff, %{amount: "12.50", paid_on: ~D[2026-11-03]})

    {:ok, view, _html} = live(conn, "/admin/payments/new")

    view
    |> form("#payment-form",
      item_params: %{
        staff_sid: staff.sid,
        amount: "12.50",
        method: "bank_transfer",
        received_on: "2026-11-05"
      }
    )
    |> render_change()

    assert has_element?(view, "#claim-offer-#{claim.id}")
    assert Ledger.list_payments() == []

    view |> element("#claim-offer-#{claim.id} button") |> render_click()

    assert Claims.get_claim!(claim.id).status == "confirmed"
    assert [payment] = Ledger.list_payments()
    assert payment.payment_claim_id == claim.id
    assert payment.received_on == ~D[2026-11-05]
  end

  test "records the hand payment when the method is cash and offers no claim", %{conn: conn} do
    staff = staff_fixture()
    claim_fixture(staff)

    {:ok, view, _html} = live(conn, "/admin/payments/new")

    view
    |> form("#payment-form",
      item_params: %{staff_sid: staff.sid, amount: "5.00", method: "cash"}
    )
    |> render_change()

    refute has_element?(view, "#claim-offer")
  end

  test "refuses a zero hand payment even when the form carries a claim link", %{conn: conn} do
    staff = staff_fixture()
    claim = claim_fixture(staff)

    {:ok, view, _html} = live(conn, "/admin/payments/new")

    render_submit(view, "save", %{
      "item_params" => %{
        "staff_sid" => staff.sid,
        "amount" => "0.00",
        "method" => "bank_transfer",
        "received_on" => "2026-11-05",
        "payment_claim_id" => claim.id
      }
    })

    assert Ledger.list_payments() == []
    assert Claims.get_claim!(claim.id).status == "pending"
    assert has_element?(view, "#flash-error")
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
