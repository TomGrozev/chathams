defmodule Chathams.ReportsTest do
  # Not async: the DB sandbox is shared with the LiveView and the fixtures
  # post scans through the ledger.
  use Chathams.DataCase, async: false

  import Chathams.AccountsFixtures
  import Chathams.ClaimsFixtures
  import Chathams.LedgerFixtures
  import Chathams.ScansFixtures

  alias Chathams.Claims
  alias Chathams.Ledger
  alias Chathams.Reports
  alias Chathams.Scans
  alias Chathams.Settings

  describe "balances/1" do
    test "lists every nonzero balance highest first, marking inactive staff and the limit" do
      reminder_limit("9.00")

      high = staff_fixture(%{first_name: "High"})
      low = staff_fixture(%{first_name: "Low"})
      inactive = staff_fixture(%{first_name: "Inactive", deactivated_at: DateTime.utc_now()})
      credit = staff_fixture(%{first_name: "Credit"})
      _zero = staff_fixture(%{first_name: "Zero"})

      posted_scan(high, "20.00")
      posted_scan(low, "5.00")
      posted_scan(inactive, "15.00")

      {:ok, _payment} =
        Ledger.record_payment(%{
          staff_sid: credit.sid,
          amount: "2.00",
          method: "bank_transfer",
          received_on: ~D[2026-11-02]
        })

      rows = Reports.balances(~D[2026-11-05])

      assert Enum.map(rows, & &1.staff.sid) == [high.sid, inactive.sid, low.sid, credit.sid]

      assert Enum.map(rows, & &1.balance) == [
               Decimal.new("20.00"),
               Decimal.new("15.00"),
               Decimal.new("5.00"),
               Decimal.new("-2.00")
             ]

      high_row = Enum.find(rows, &(&1.staff.sid == high.sid))
      inactive_row = Enum.find(rows, &(&1.staff.sid == inactive.sid))

      assert high_row.active
      assert high_row.above_limit
      refute inactive_row.active
      refute inactive_row.above_limit
    end

    test "judges the limit on the balance less pending claims" do
      reminder_limit("9.00")
      staff = staff_fixture()

      posted_scan(staff, "20.00")
      _pending = claim_fixture(staff, %{amount: "15.00"})

      assert [row] = Reports.balances(~D[2026-11-05])
      assert Decimal.equal?(row.balance, Decimal.new("20.00"))
      refute row.above_limit
    end

    test "is as of the end of the chosen date" do
      staff = staff_fixture()
      posted_scan(staff, "10.00", %{collected_on: ~D[2026-10-01]})
      posted_scan(staff, "5.00", %{collected_on: ~D[2026-11-01]})

      assert [row] = Reports.balances(~D[2026-10-01])
      assert Decimal.equal?(row.balance, Decimal.new("10.00"))

      assert [row] = Reports.balances(~D[2026-11-01])
      assert Decimal.equal?(row.balance, Decimal.new("15.00"))
    end

    test "leaves out an excluded page" do
      staff = staff_fixture()
      {scan, _purchase} = posted_scan(staff, "10.00")
      page = hd(Scans.get_scan_with_pages!(scan.id).pages)

      {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)

      assert Reports.balances(nil) == []
    end
  end

  describe "collections/2" do
    test "counts scans and purchases and totals each collection" do
      one = staff_fixture()
      two = staff_fixture()
      three = staff_fixture()

      posted_scan(one, "10.00", %{collected_on: ~D[2026-10-01]})
      posted_scan(two, "5.00", %{collected_on: ~D[2026-11-01]})
      posted_scan(three, "7.00", %{collected_on: ~D[2026-11-01]})

      assert [november, october] = Reports.collections(nil, nil)

      assert november.collected_on == ~D[2026-11-01]
      assert november.scans == 2
      assert november.purchases == 2
      assert Decimal.equal?(november.total, Decimal.new("12.00"))

      assert october.collected_on == ~D[2026-10-01]
      assert october.scans == 1
      assert october.purchases == 1
      assert Decimal.equal?(october.total, Decimal.new("10.00"))
    end

    test "filters on the collection date, both ends inclusive" do
      one = staff_fixture()
      two = staff_fixture()
      posted_scan(one, "10.00", %{collected_on: ~D[2026-10-01]})
      posted_scan(two, "5.00", %{collected_on: ~D[2026-11-01]})

      assert [row] = Reports.collections(~D[2026-11-01], ~D[2026-11-01])
      assert row.collected_on == ~D[2026-11-01]
    end

    test "drops purchases on an excluded page" do
      staff = staff_fixture()
      {scan, _purchase} = posted_scan(staff, "10.00")
      page = hd(Scans.get_scan_with_pages!(scan.id).pages)

      {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)

      assert [row] = Reports.collections(nil, nil)
      assert row.scans == 1
      assert row.purchases == 0
      assert Decimal.equal?(row.total, Decimal.new("0.00"))
    end
  end

  describe "payments/2" do
    test "lists payments in the date range and totals them by method" do
      staff = staff_fixture()

      {:ok, _cash} = payment(staff, "5.00", "cash", ~D[2026-10-05])
      {:ok, _bank} = payment(staff, "3.00", "bank_transfer", ~D[2026-10-10])
      {:ok, _later} = payment(staff, "2.00", "cash", ~D[2026-11-02])

      report = Reports.payments(~D[2026-10-01], ~D[2026-10-31])

      assert Enum.map(report.payments, & &1.amount) == [
               Decimal.new("5.00"),
               Decimal.new("3.00")
             ]

      assert Decimal.equal?(report.totals.cash, Decimal.new("5.00"))
      assert Decimal.equal?(report.totals.bank_transfer, Decimal.new("3.00"))
      assert Decimal.equal?(report.totals.all, Decimal.new("8.00"))
    end

    test "compares each cash count with the cash paid since the previous count" do
      staff = staff_fixture()
      {:ok, _cash} = payment(staff, "5.00", "cash", ~D[2026-10-05])
      {:ok, _later} = payment(staff, "2.00", "cash", ~D[2026-11-02])

      {:ok, first} = Ledger.record_cash_count(%{counted_on: ~D[2026-10-06], amount: "4.00"})
      {:ok, second} = Ledger.record_cash_count(%{counted_on: ~D[2026-11-03], amount: "6.00"})

      report = Reports.payments(nil, nil)
      assert [first_row, second_row] = report.cash_counts

      assert first_row.cash_count.id == first.id
      assert Decimal.equal?(first_row.cash_since_previous, Decimal.new("5.00"))
      assert Decimal.equal?(first_row.difference, Decimal.new("-1.00"))

      assert second_row.cash_count.id == second.id
      assert Decimal.equal?(second_row.cash_since_previous, Decimal.new("2.00"))
      assert Decimal.equal?(second_row.difference, Decimal.new("4.00"))
    end

    test "drops a cash payment on an excluded page" do
      staff = staff_fixture()
      {scan, _purchase, cash} = posted_scan_with_cash(staff, "10.00", "4.00")
      page = hd(Scans.get_scan_with_pages!(scan.id).pages)

      {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)

      report = Reports.payments(nil, nil)
      refute Enum.any?(report.payments, &(&1.id == cash.id))
      assert Decimal.equal?(report.totals.all, Decimal.new("0.00"))
    end
  end

  describe "adjustments/2" do
    test "lists adjustments in the date range with a signed total" do
      staff = staff_fixture()
      {:ok, _plus} = adjustment(staff, "10.00", ~D[2026-10-01])
      {:ok, _minus} = adjustment(staff, "-3.00", ~D[2026-10-02])
      {:ok, _later} = adjustment(staff, "2.00", ~D[2026-11-01])

      report = Reports.adjustments(~D[2026-10-01], ~D[2026-10-31])

      assert Enum.map(report.adjustments, & &1.amount) == [
               Decimal.new("-3.00"),
               Decimal.new("10.00")
             ]

      assert Decimal.equal?(report.total, Decimal.new("7.00"))
    end
  end

  describe "statement/1" do
    test "gives each collection its records, its claims and the running balance" do
      staff = staff_fixture()
      {_scan, _purchase} = posted_scan(staff, "10.00", %{collected_on: ~D[2026-11-01]})
      {:ok, _payment} = payment(staff, "4.00", "cash", ~D[2026-11-02])
      _claim = claim_fixture(staff, %{amount: "6.00", paid_on: ~D[2026-11-03]})

      statement = Reports.statement(staff)

      assert statement.staff.sid == staff.sid
      assert Decimal.equal?(statement.balance, Decimal.new("6.00"))

      assert [open, collection] = statement.entries
      assert open.collected_on == nil
      assert length(open.payments) == 1
      assert [claim] = open.claims
      assert claim.paid_on == ~D[2026-11-03]
      assert Decimal.equal?(open.closing_balance, Decimal.new("6.00"))

      assert collection.collected_on == ~D[2026-11-01]
      assert length(collection.purchases) == 1
      assert Decimal.equal?(collection.closing_balance, Decimal.new("10.00"))
    end

    test "keeps a collection that holds only a claim" do
      staff = staff_fixture()
      posted_scan(staff, "10.00", %{collected_on: ~D[2026-11-01]})
      _claim = claim_fixture(staff, %{amount: "2.00", paid_on: ~D[2026-11-02]})

      statement = Reports.statement(staff)

      assert [open, _collection] = statement.entries
      assert open.collected_on == nil
      assert [claim] = open.claims
      assert claim.amount == Decimal.new("2.00")
    end

    test "leaves out purchases and payments on an excluded page" do
      staff = staff_fixture()
      {scan, _purchase, _cash} = posted_scan_with_cash(staff, "10.00", "4.00")
      page = hd(Scans.get_scan_with_pages!(scan.id).pages)

      {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)

      statement = Reports.statement(staff)
      assert statement.entries == []
      assert Decimal.equal?(statement.balance, Decimal.new("0.00"))
    end

    test "shows a credit rather than a negative balance" do
      staff = staff_fixture()
      {:ok, _payment} = payment(staff, "2.00", "bank_transfer", ~D[2026-11-02])

      statement = Reports.statement(staff)
      assert Decimal.equal?(statement.balance, Decimal.new("-2.00"))
      assert [entry] = statement.entries
      assert Decimal.equal?(entry.closing_balance, Decimal.new("-2.00"))
    end
  end

  describe "home/0" do
    test "gives the total owed, the active staff above the limit, scans in review and pending claims" do
      reminder_limit("9.00")

      high = staff_fixture()
      low = staff_fixture()
      inactive = staff_fixture(%{deactivated_at: DateTime.utc_now()})
      credit = staff_fixture()

      posted_scan(high, "20.00")
      posted_scan(low, "5.00")
      posted_scan(inactive, "15.00")
      {:ok, _payment} = payment(credit, "2.00", "bank_transfer", ~D[2026-11-02])

      _in_review = scan_fixture(%{status: "in_review", uploaded_at: DateTime.utc_now()})
      _claim = claim_fixture(high)
      {:ok, _confirmed_claim} = Claims.confirm_claim(claim_fixture(low))

      summary = Reports.home()

      assert Decimal.equal?(summary.total_owed, Decimal.new("35.00"))
      assert summary.above_limit == 1
      assert summary.scans_in_review == 1
      assert summary.pending_claims == 1
    end

    test "counts no scan in review when every scan is posted" do
      staff = staff_fixture()
      posted_scan(staff, "5.00")

      assert Reports.home().scans_in_review == 0
    end
  end

  defp reminder_limit(amount) do
    Settings.ensure_exists!()
    |> Ecto.Changeset.change(reminder_limit: Decimal.new(amount))
    |> Repo.update!()
  end

  defp payment(staff, amount, method, received_on) do
    Ledger.record_payment(%{
      staff_sid: staff.sid,
      amount: amount,
      method: method,
      received_on: received_on
    })
  end

  defp adjustment(staff, amount, entry_date) do
    Ledger.record_adjustment(%{
      staff_sid: staff.sid,
      amount: amount,
      reason: "test",
      entry_date: entry_date
    })
  end
end
