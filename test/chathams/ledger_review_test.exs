defmodule Chathams.LedgerReviewTest do
  # Not async: the Directory test adapter is a named process.
  use Chathams.DataCase, async: false

  import Chathams.AccountsFixtures
  import Chathams.DirectoryFixtures
  import Chathams.ScansFixtures

  alias Chathams.Ledger
  alias Chathams.Ledger.{CashPaidBoxRead, Payment, Purchase}
  alias Chathams.Repo
  alias Chathams.Scan.{BoxRead, PageRead, RowRead}
  alias Chathams.Scans

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    :ok
  end

  test "list_review_pages/1 returns pages, rows and boxes, including blank rows" do
    staff = staff_fixture()

    scan =
      ingested([
        page(1, [
          row(1, staff.sid, [
            box(:price_box, 2, "1.20"),
            box(:price_box, 1, "2.00"),
            box(:cash_paid_box, 1, "5.00")
          ]),
          row(2, nil, [])
        ])
      ])

    assert [%{page: %{number: 1}, rows: [first, second]}] = Ledger.list_review_pages(scan)
    assert first.row.staff.sid == staff.sid
    assert [%Purchase{number: 1}, %Purchase{number: 2}, %CashPaidBoxRead{number: 1}] = first.boxes
    assert second.boxes == []
  end

  test "will_post/1 counts what Post changes and skips excluded pages" do
    staff = staff_fixture()

    scan =
      ingested([
        page(1, [
          row(1, staff.sid, [
            box(:price_box, 1, "1.20"),
            box(:price_box, 2, "2.30"),
            box(:cash_paid_box, 1, "5.00")
          ])
        ]),
        page(2, [row(1, staff.sid, [box(:price_box, 1, "9.00")])])
      ])

    [p1, p2] = Ledger.list_review_pages(scan)
    [_b1, b2, _cash] = hd(p1.rows).boxes
    {:ok, _} = Ledger.mark_box_empty(scan, b2)
    {:ok, _} = Ledger.exclude_page(scan, p2.page, :duplicate)

    summary = Ledger.will_post(scan)
    assert summary.purchases == 1
    assert Decimal.equal?(summary.purchase_total, "1.20")
    assert summary.cash_payments == 1
    assert Decimal.equal?(summary.cash_total, "5.00")
    assert summary.staff == 1
    assert [%{number: 2}] = summary.excluded_pages
  end

  test "will_post/1 counts only staff whose balance changes" do
    [even, owing] = [staff_fixture(), staff_fixture()]

    scan =
      ingested([
        page(1, [
          row(1, even.sid, [box(:price_box, 1, "5.00"), box(:cash_paid_box, 1, "5.00")]),
          row(2, owing.sid, [box(:price_box, 1, "5.00")]),
          row(3, owing.sid, [box(:price_box, 1, "1.00")])
        ])
      ])

    assert Ledger.will_post(scan).staff == 1
  end

  test "will_post/1 follows corrected payments, including a legacy payment with no box link" do
    staff = staff_fixture()

    scan =
      ingested([
        page(1, [
          row(1, staff.sid, [
            box(:price_box, 1, "10.00"),
            box(:cash_paid_box, 1, "4.00")
          ])
        ])
      ])

    {:ok, posted} = Ledger.post_scan(scan)
    payment = Repo.get_by!(Payment, staff_sid: staff.sid)

    assert {:ok, _} = Ledger.correct_payment(posted, payment, "6.00", "Misread cash box")
    assert %{cash_payments: 1, cash_total: total} = Ledger.will_post(posted)
    assert Decimal.equal?(total, "6.00")

    Repo.query!("update payments set cash_paid_box_read_id = null where id = $1", [payment.id])

    Repo.query!("update cash_paid_box_reads set amount = 4.00 where id = $1", [
      payment.cash_paid_box_read_id
    ])

    legacy = Repo.get!(Payment, payment.id)
    assert {:ok, _} = Ledger.correct_payment(posted, legacy, "5.00", "Legacy cash box")
    assert %{cash_payments: 1, cash_total: legacy_total} = Ledger.will_post(posted)
    assert Decimal.equal?(legacy_total, "5.00")

    assert {:ok, _} = Ledger.correct_payment(posted, legacy, "10.00", "Paid in full")
    assert Ledger.will_post(posted).staff == 0
  end

  test "add_box_amount/5 fills a box read as empty and it posts" do
    staff = staff_fixture()
    scan = ingested([page(1, [row(1, staff.sid, [box(:price_box, 1, "1.00")])])])
    [%{rows: [%{row: row}]}] = Ledger.list_review_pages(scan)

    assert {:ok, %Purchase{number: 3, review_state: "saved"}} =
             Ledger.add_box_amount(scan, row, :price_box, 3, "4.30")

    assert {:error, %Ecto.Changeset{}} = Ledger.add_box_amount(scan, row, :price_box, 4, "x")
    assert {:error, %Ecto.Changeset{}} = Ledger.add_box_amount(scan, row, :price_box, 4, "1.234")
    assert {:error, %Ecto.Changeset{}} = Ledger.add_box_amount(scan, row, :price_box, 4, "NaN")

    assert {:error, %Ecto.Changeset{}} =
             Ledger.add_box_amount(scan, row, :price_box, 4, "100000000")

    assert Decimal.equal?(Ledger.will_post(scan).purchase_total, "5.30")
  end

  test "find_row_owners/1 ranks a misread sid by matching positions" do
    near = staff_fixture(%{sid: "WHR0412", first_name: "Ana", last_name: "Reid"})
    _far = staff_fixture(%{sid: "ZZZ9999"})
    entry = entry_fixture(%{sid: "WHR0419", first_name: "Bo", last_name: "Lin"})

    assert [%{source: :staff, sid: sid, hits: 6}, %{source: :directory, sid: dir_sid}] =
             Ledger.find_row_owners("WHR0?12")

    assert sid == near.sid
    assert dir_sid == entry.sid
    assert [%{sid: "WHR0412"}] = Ledger.find_row_owners("reid")
    assert Ledger.find_row_owners("  ") == []
  end

  test "ensure_ingested/1 fills a read scan once and is safe to call twice" do
    staff = staff_fixture()
    scan = scan_fixture(%{status: "reading"})

    :ok =
      Scans.record_reading(scan, [
        page(1, [row(1, staff.sid, [box(:price_box, 1, "1.20")])])
      ])

    # Simulate a reading stored before ingest ran on the read path.
    forget_ingest!(scan.id)
    scan = Scans.get_scan_with_pages!(scan.id)

    assert Decimal.equal?(Ledger.will_post(scan).purchase_total, "0.00")

    assert :ok = Ledger.ensure_ingested(scan)
    assert [%{rows: [%{boxes: [%Purchase{number: 1}]}]}] = Ledger.list_review_pages(scan)
    assert Decimal.equal?(Ledger.will_post(scan).purchase_total, "1.20")

    assert :ok = Ledger.ensure_ingested(scan)
    assert [%{rows: [%{boxes: [%Purchase{number: 1}]}]}] = Ledger.list_review_pages(scan)
  end

  defp ingested(reads) do
    scan = scan_fixture(%{status: "reading"})
    :ok = Scans.record_reading(scan, reads)
    {:ok, scan} = Ledger.ingest_scan(Scans.get_scan_with_pages!(scan.id))
    scan
  end

  defp forget_ingest!(scan_id) do
    rows =
      "select r.id from scan_rows r join scan_pages p on p.id = r.page_id where p.scan_id = $1"

    Repo.query!("delete from purchases where row_id in (#{rows})", [scan_id])
    Repo.query!("delete from cash_paid_box_reads where row_id in (#{rows})", [scan_id])

    Repo.query!(
      "delete from scan_rows where page_id in (select id from scan_pages where scan_id = $1)",
      [scan_id]
    )
  end

  defp page(number, rows) do
    %PageRead{
      number: number,
      status: :ok,
      image: <<137, 80, 78, 71, number>>,
      width_px: 2480,
      height_px: 3508,
      dpi: 300,
      template: Chathams.Sheet.Template,
      template_version: 1,
      markers: [],
      rows: rows
    }
  end

  defp row(number, nil, boxes) do
    %RowRead{
      number: number,
      kind: :blank,
      sid: "???????",
      sid_source: :sid_cells,
      cells: [],
      boxes: boxes
    }
  end

  defp row(number, sid, boxes) do
    %RowRead{
      number: number,
      kind: :printed,
      sid: sid,
      sid_source: :qr_code,
      cells: [],
      boxes: boxes
    }
  end

  defp box(kind, number, amount) do
    %BoxRead{
      kind: kind,
      number: number,
      amount: Decimal.new(amount),
      characters: [%{char: "1", score: 0.99, x_px: 0}],
      score: 0.99,
      cuts: [],
      crop: <<1, 2, 3>>
    }
  end
end
