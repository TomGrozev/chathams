defmodule ChathamsWeb.Portal.ClaimsLiveTest do
  # Not async: the LiveView shares the test's DB sandbox connection.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures
  import Chathams.ClaimsFixtures

  alias Chathams.Claims
  alias Chathams.Settings

  test "shows the bank details and the sid as the payment reference", %{conn: conn} do
    staff = staff_fixture()

    {:ok, view, _html} = live(log_in(conn, staff), ~p"/claims")

    assert has_element?(view, "#payment-details", Settings.get(:bank_details))
    assert has_element?(view, "#payment-reference", staff.sid)
    assert has_element?(view, "#claim-form")
    assert has_element?(view, "#no-claims")
  end

  test "keeps and escapes the line breaks in the bank details", %{conn: conn} do
    staff = staff_fixture()
    Settings.ensure_exists!()

    Settings.get()
    |> Ecto.Changeset.change(bank_details: "Bank: Chathams\nAcct: 12-3456 <script>")
    |> Chathams.Repo.update!()

    {:ok, view, html} = live(log_in(conn, staff), ~p"/claims")

    assert has_element?(view, "#payment-details p.pt-linebreaks")
    assert html =~ "Bank: Chathams\nAcct: 12-3456 &lt;script&gt;"
    refute html =~ "12-3456 <script>"
  end

  test "claims a bank transfer and shows it as pending", %{conn: conn} do
    staff = staff_fixture()
    {:ok, view, _html} = live(log_in(conn, staff), ~p"/claims")

    view
    |> form("#claim-form",
      claim: %{amount: "12.50", paid_on: "2026-11-03", note: "Rent share"}
    )
    |> render_submit()

    assert [claim] = Claims.list_claims(staff)
    assert claim.note == "Rent share"
    assert has_element?(view, "#claim-#{claim.id}", "$12.50")
    assert has_element?(view, "#claim-#{claim.id}-status", "Pending")
  end

  test "shows the date error and keeps what was typed when the date is unusable", %{conn: conn} do
    staff = staff_fixture()
    {:ok, view, _html} = live(log_in(conn, staff), ~p"/claims")

    html =
      view
      |> form("#claim-form", claim: %{amount: "12.50", paid_on: "275760-01-01", note: "Rent"})
      |> render_submit()

    assert html =~ "must be a date"
    assert has_element?(view, "#claim-form input[name='claim[amount]'][value='12.50']")
    assert Claims.list_claims(staff) == []
  end

  test "claims at zero and in credit", %{conn: conn} do
    staff = staff_fixture()
    {:ok, view, _html} = live(log_in(conn, staff), ~p"/claims")

    view
    |> form("#claim-form", claim: %{amount: "0.00", paid_on: "2026-11-03"})
    |> render_submit()

    assert [claim] = Claims.list_claims(staff)
    assert Decimal.equal?(claim.amount, Decimal.new("0.00"))
    assert has_element?(view, "#claim-#{claim.id}")
  end

  test "cancels the staff member's own pending claim and offers no edit", %{conn: conn} do
    staff = staff_fixture()
    claim = claim_fixture(staff)
    {:ok, view, _html} = live(log_in(conn, staff), ~p"/claims")

    assert has_element?(view, "#claim-#{claim.id}")
    refute has_element?(view, "#claim-#{claim.id} form")
    refute has_element?(view, "#claim-#{claim.id} a", "Edit")

    view |> element("#cancel-claim-#{claim.id}") |> render_click()

    assert Claims.get_claim!(claim.id).status == "cancelled"
    assert has_element?(view, "#claim-#{claim.id}-status", "Cancelled")
    refute has_element?(view, "#cancel-claim-#{claim.id}")
  end

  test "shows a rejected claim and its reason", %{conn: conn} do
    staff = staff_fixture()
    claim = claim_fixture(staff)
    {:ok, _} = Claims.reject_claim(claim, "No reference on the transfer")

    {:ok, view, _html} = live(log_in(conn, staff), ~p"/claims")

    assert has_element?(view, "#claim-#{claim.id}-status", "Rejected")
    assert has_element?(view, "#claim-#{claim.id}-reason", "No reference on the transfer")
  end

  test "shows only the signed-in staff member's claims", %{conn: conn} do
    staff = staff_fixture()
    other = staff_fixture()
    own = claim_fixture(staff)
    theirs = claim_fixture(other, %{amount: "99.00"})

    {:ok, view, _html} = live(log_in(conn, staff), ~p"/claims")

    assert has_element?(view, "#claim-#{own.id}")
    refute has_element?(view, "#claim-#{theirs.id}")
    refute has_element?(view, "#claims-list", "99.00")
  end

  defp log_in(conn, staff) do
    n = System.unique_integer([:positive])

    {:ok, user} =
      Blank.Accounts.create_ueberauth_user(%{
        email: "person-#{n}@example.com",
        name: "Person #{n}",
        provider: "adfs",
        external_uid: staff.sid,
        external_id: staff.sid
      })

    {:ok, user} = user |> Ecto.Changeset.change(roles: [:member]) |> Chathams.Repo.update()
    token = Blank.Accounts.generate_user_session_token(user)
    Plug.Test.init_test_session(conn, %{"user_token" => token})
  end
end
