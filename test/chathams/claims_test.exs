defmodule Chathams.ClaimsTest do
  use Chathams.DataCase, async: true

  import Chathams.AccountsFixtures
  import Chathams.ClaimsFixtures

  alias Blank.Audit
  alias Blank.Audit.AuditLog
  alias Chathams.Claims
  alias Chathams.Ledger

  describe "create_claim/2" do
    test "records a pending claim with amount, date paid and note" do
      staff = staff_fixture()

      assert {:ok, claim} =
               Claims.create_claim(staff, %{
                 amount: "12.50",
                 paid_on: ~D[2026-11-03],
                 note: "Rent share"
               })

      assert claim.staff_sid == staff.sid
      assert claim.status == "pending"
      assert claim.paid_on == ~D[2026-11-03]
      assert claim.note == "Rent share"
      assert Decimal.equal?(claim.amount, Decimal.new("12.50"))
      assert [%{id: claim_id}] = Claims.list_claims(staff)
      assert claim_id == claim.id
      assert [%{id: ^claim_id}] = Claims.list_claims()
    end

    test "is allowed at zero and in credit" do
      staff = staff_fixture()
      assert {:ok, zero} = Claims.create_claim(staff, %{amount: "0.00", paid_on: ~D[2026-11-01]})
      assert Decimal.equal?(zero.amount, Decimal.new("0.00"))

      {:ok, _payment} =
        Ledger.record_payment(%{
          staff_sid: staff.sid,
          amount: "20.00",
          method: "bank_transfer",
          received_on: ~D[2026-11-01]
        })

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-20.00"))

      assert {:ok, in_credit} =
               Claims.create_claim(staff, %{amount: "32.00", paid_on: ~D[2026-11-02]})

      assert Decimal.equal?(in_credit.amount, Decimal.new("32.00"))
    end

    test "defaults the paid date to today" do
      staff = staff_fixture()

      assert {:ok, claim} = Claims.create_claim(staff, %{amount: "1.00"})
      assert claim.paid_on == Chathams.Clock.today()
    end

    test "refuses a missing or negative amount, and a person with no staff record" do
      staff = staff_fixture()

      assert {:error, changeset} = Claims.create_claim(staff, %{paid_on: ~D[2026-11-01]})
      assert errors_on(changeset).amount

      assert {:error, changeset} =
               Claims.create_claim(staff, %{amount: "-1.00", paid_on: ~D[2026-11-01]})

      assert errors_on(changeset).amount

      assert {:error, changeset} =
               Claims.create_claim("NOPE999", %{amount: "1.00", paid_on: ~D[2026-11-01]})

      assert errors_on(changeset).staff_sid
      assert Claims.list_claims() == []
    end
  end

  describe "cancel_claim/2" do
    test "cancels the staff member's own pending claim once" do
      staff = staff_fixture()
      claim = claim_fixture(staff)

      assert {:ok, cancelled} = Claims.cancel_claim(staff, claim)
      assert cancelled.status == "cancelled"
      assert {:error, :not_pending} = Claims.cancel_claim(staff, claim)
    end

    test "cannot cancel another staff member's claim" do
      owner = staff_fixture()
      other = staff_fixture()
      claim = claim_fixture(owner)

      assert {:error, :not_found} = Claims.cancel_claim(other, claim)
      assert {:error, :not_found} = Claims.cancel_claim(other, claim.id)
      assert Chathams.Repo.get!(Chathams.Claims.PaymentClaim, claim.id).status == "pending"
    end

    test "cannot cancel a confirmed claim" do
      staff = staff_fixture()
      claim = claim_fixture(staff)

      assert {:ok, _confirmed} = Claims.confirm_claim(claim)
      assert {:error, :not_pending} = Claims.cancel_claim(staff, claim)
    end
  end

  describe "confirm_claim/3" do
    test "creates the linked bank transfer payment and reduces the balance" do
      staff = staff_fixture()
      claim = claim_fixture(staff, %{amount: "12.50", paid_on: ~D[2026-11-03]})

      assert {:ok, confirmed} = Claims.confirm_claim(claim)
      assert confirmed.status == "confirmed"

      assert [payment] = Ledger.list_payments()
      assert payment.payment_claim_id == claim.id
      assert payment.staff_sid == staff.sid
      assert payment.method == "bank_transfer"
      assert payment.received_on == ~D[2026-11-03]
      assert Decimal.equal?(payment.amount, Decimal.new("12.50"))
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-12.50"))
    end

    test "corrects the amount and date the admin confirms" do
      staff = staff_fixture()
      claim = claim_fixture(staff, %{amount: "12.50", paid_on: ~D[2026-11-03]})

      assert {:ok, confirmed} =
               Claims.confirm_claim(claim, %{amount: "10.00", received_on: "2026-11-05"})

      assert Decimal.equal?(confirmed.amount, Decimal.new("12.50"))
      assert [payment] = Ledger.list_payments()
      assert Decimal.equal?(payment.amount, Decimal.new("10.00"))
      assert payment.received_on == ~D[2026-11-05]
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-10.00"))
    end

    test "confirms a zero claim with a zero payment" do
      staff = staff_fixture()
      claim = claim_fixture(staff, %{amount: "0.00"})

      assert {:ok, _confirmed} = Claims.confirm_claim(claim)
      assert [payment] = Ledger.list_payments()
      assert Decimal.equal?(payment.amount, Decimal.new("0.00"))
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("0.00"))
    end

    test "writes an audit entry and cannot count one claim twice" do
      staff = staff_fixture()
      claim = claim_fixture(staff)

      assert {:ok, _confirmed} = Claims.confirm_claim(claim)

      assert [log] = Audit.list_all(where: [action: "app.payment_claim_confirmed"])
      assert log.params["claim_id"] == claim.id
      assert log.params["staff_sid"] == staff.sid
      assert log.params["amount"] == "10.00"

      assert {:error, :not_pending} = Claims.confirm_claim(claim)
      assert [_one] = Ledger.list_payments()
    end

    test "returns not found for an unknown claim" do
      assert {:error, :not_found} = Claims.confirm_claim(999_999)
    end
  end

  describe "reject_claim/3" do
    test "requires a reason and stores it for the staff member" do
      staff = staff_fixture()
      claim = claim_fixture(staff)

      assert {:error, %Ecto.Changeset{} = changeset} = Claims.reject_claim(claim, "   ")
      assert "can't be blank" in errors_on(changeset).rejection_reason
      assert Chathams.Repo.get!(Chathams.Claims.PaymentClaim, claim.id).status == "pending"

      assert {:ok, rejected} = Claims.reject_claim(claim, "  No reference on the transfer ")
      assert rejected.status == "rejected"
      assert rejected.rejection_reason == "No reference on the transfer"

      assert Ledger.list_payments() == []
      assert [log] = Audit.list_all(where: [action: "app.payment_claim_rejected"])
      assert log.params["reason"] == "No reference on the transfer"
      assert {:error, :not_pending} = Claims.reject_claim(claim, "again")
    end
  end

  describe "pending_claims/1" do
    test "lists only pending claims, oldest paid date first" do
      staff = staff_fixture()
      later = claim_fixture(staff, %{amount: "2.00", paid_on: ~D[2026-11-05]})
      earlier = claim_fixture(staff, %{amount: "1.00", paid_on: ~D[2026-11-01]})
      confirmed = claim_fixture(staff, %{amount: "3.00", paid_on: ~D[2026-11-02]})
      assert {:ok, _} = Claims.confirm_claim(confirmed)

      assert [^earlier, ^later] = Claims.pending_claims(staff)
      assert [%{id: earlier_id}, %{id: later_id}] = Claims.pending_claims(staff.sid)
      assert earlier_id == earlier.id
      assert later_id == later.id
      assert [] = Claims.pending_claims(staff_fixture())
    end
  end

  describe "the ledger payment of a claim" do
    test "keeps a zero payment refused unless it links a claim" do
      staff = staff_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.record_payment(%{
                 staff_sid: staff.sid,
                 amount: "0.00",
                 method: "bank_transfer"
               })

      assert errors_on(changeset).amount
      assert Ledger.list_payments() == []
    end

    test "keeps the actor who confirmed the claim on the audit context" do
      staff = staff_fixture()
      claim = claim_fixture(staff)

      {:ok, actor_user} =
        Blank.Accounts.register_user(%{
          email: "actor-#{System.unique_integer([:positive])}@example.com",
          password: "Str0ng!Passw0rd"
        })

      actor = %AuditLog{user_id: actor_user.id, user_agent: "test", extra: %{}}

      assert {:ok, _} = Claims.confirm_claim(claim, %{}, audit_context: actor)

      [log] = Audit.list_all(where: [action: "app.payment_claim_confirmed"])
      assert log.user_id == actor_user.id
      assert [recorded] = Audit.list_all(where: [action: "app.payment_recorded"])
      assert recorded.params["payment_claim_id"] == claim.id
    end
  end
end
