defmodule Chathams.IngestTest do
  # Not async: the Directory test adapter is a named process.
  use Chathams.DataCase, async: false

  import Chathams.AccountsFixtures
  import Chathams.ScansFixtures

  alias Chathams.Ledger
  alias Chathams.Ledger.{Flag, Purchase, Row}
  alias Chathams.Repo
  alias Chathams.Scan.{BoxRead, PageRead, RowRead}
  alias Chathams.Scans
  alias Chathams.Scans.Page

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    :ok
  end

  test "record_reading/2 ingests rows, boxes and flags before the scan is in review" do
    staff = staff_fixture()
    scan = scan_fixture(%{status: "reading"})

    :ok =
      Scans.record_reading(scan, [
        page(1, [row(1, staff.sid, [price_box(1, "2.00", 0.4)])])
      ])

    stored = Scans.get_scan!(scan.id)
    assert stored.status == "in_review"
    assert [%Page{}] = Scans.get_scan_with_pages!(scan.id).pages

    assert [%{rows: [%{row: %Row{staff_sid: sid}, boxes: [%Purchase{}]}]}] =
             Ledger.list_review_pages(stored)

    assert sid == staff.sid
    assert [%Flag{kind: :low_score_amount}] = Ledger.list_flags(stored)
  end

  test "a late reading for a scan already in review leaves its pages and rows alone" do
    staff = staff_fixture()
    scan = scan_fixture(%{status: "reading"})

    :ok =
      Scans.record_reading(scan, [
        page(1, [row(1, staff.sid, [price_box(1, "2.00", 0.99)])])
      ])

    :ok =
      Scans.record_reading(scan, [
        page(2, [row(1, staff.sid, [price_box(1, "9.00", 0.99)])])
      ])

    stored = Scans.get_scan_with_pages!(scan.id)
    assert stored.status == "in_review"
    assert stored.page_count == 1
    assert [%Page{number: 1}] = stored.pages

    assert [%{rows: [%{boxes: [%Purchase{read_amount: read_amount}]}]}] =
             Ledger.list_review_pages(stored)

    assert Decimal.equal?(read_amount, "2.00")
  end

  test "a late reading for a posted scan is dropped and the scan stays posted" do
    staff = staff_fixture()
    scan = scan_fixture(%{status: "reading"})

    :ok =
      Scans.record_reading(scan, [
        page(1, [row(1, staff.sid, [price_box(1, "2.00", 0.99)])])
      ])

    {:ok, posted} = Ledger.post_scan(Scans.get_scan!(scan.id))

    :ok =
      Scans.record_reading(posted, [
        page(2, [row(1, staff.sid, [price_box(1, "9.00", 0.99)])])
      ])

    stored = Scans.get_scan_with_pages!(posted.id)
    assert stored.status == "posted"
    assert stored.page_count == 1
    assert [%Page{number: 1}] = stored.pages
    assert [%{rows: [%{boxes: [%Purchase{}]}]}] = Ledger.list_review_pages(stored)
  end

  test "a stored reading flags a duplicate before any screen opens either scan" do
    staff = staff_fixture()

    reads = fn ->
      [
        page(1, [
          row(1, staff.sid, [
            price_box(1, "1.00", 0.99),
            price_box(2, "2.00", 0.99),
            price_box(3, "3.00", 0.99)
          ])
        ])
      ]
    end

    earlier = scan_fixture(%{status: "reading", original_file_name: "earlier.pdf"})
    :ok = Scans.record_reading(earlier, reads.())
    assert [%{rows: [_row]}] = Ledger.list_review_pages(earlier)

    later = scan_fixture(%{status: "reading", original_file_name: "later.pdf"})
    :ok = Scans.record_reading(later, reads.())

    assert [%Flag{kind: :duplicate_page, page: %Page{scan_id: scan_id}}] =
             Ledger.list_flags(later)

    assert scan_id == later.id
  end

  test "post_scan/2 ingests a reading stored before rows existed and blocks on its flags" do
    staff = staff_fixture()
    scan = scan_fixture(%{status: "in_review"})

    :ok =
      Scans.record_reading(scan, [
        page(1, [row(1, staff.sid, [price_box(1, "2.00", 0.4)])])
      ])

    forget_ingest!(scan.id)

    stored = Scans.get_scan!(scan.id)
    assert [%{rows: []}] = Ledger.list_review_pages(stored)

    assert {:error, {:blocked, blockers}} = Ledger.post_scan(stored)
    assert Enum.any?(blockers, &match?({:open_flag, %Flag{kind: :low_score_amount}}, &1))
    assert Scans.get_scan!(scan.id).status == "in_review"
    assert [%{rows: [%{boxes: [%Purchase{}]}]}] = Ledger.list_review_pages(stored)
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

  defp price_box(number, amount, score) do
    %BoxRead{
      kind: :price_box,
      number: number,
      amount: Decimal.new(amount),
      characters: [%{char: "1", score: score, x_px: 0}],
      score: score,
      cuts: [],
      crop: <<1, 2, 3>>
    }
  end
end
