defmodule ChathamsWeb.Admin.DuplicateCompareTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures
  import Chathams.ScansFixtures

  alias Chathams.Ledger
  alias Chathams.Scan.{BoxRead, PageRead, RowRead}
  alias Chathams.Scans

  test "marks the matching boxes and Escape closes the compare view", %{conn: conn} do
    staff = staff_fixture()

    earlier = [
      page(1, [
        printed_row(1, staff.sid, [
          price_box(1, "1.00"),
          price_box(2, "2.00"),
          price_box(3, "3.00"),
          price_box(4, "4.00"),
          price_box(5, "5.00")
        ])
      ])
    ]

    later = [
      page(1, [
        printed_row(1, staff.sid, [
          price_box(1, "1.00"),
          price_box(2, "2.00"),
          price_box(3, "3.00"),
          price_box(4, "4.00"),
          price_box(5, "9.00")
        ])
      ])
    ]

    {scan, duplicate} = duplicate_setup(earlier, later)
    {:ok, view, _html} = live_compare(conn, scan)

    overlay = "#duplicate-compare-overlay-#{duplicate.id}"

    assert has_element?(view, "#duplicate-compare-open-#{duplicate.id}")
    refute has_element?(view, overlay)

    view |> element("#duplicate-compare-open-#{duplicate.id}") |> render_click()

    assert has_element?(view, overlay)
    html = render(view)
    assert html =~ "Fingerprint match 80 percent"
    assert html =~ "4 of 5 sample boxes the same"
    assert mark_count(html, "match") == 8
    assert mark_count(html, "differs") == 2
    assert mark_count(html, "missing") == 0

    view |> element(overlay) |> render_keydown(%{"key" => "Escape"})
    refute has_element?(view, overlay)
  end

  test "excludes the page and closes the flag from the compare view", %{conn: conn} do
    staff = staff_fixture()
    reads = [page(1, [printed_row(1, staff.sid, three_price_boxes())])]

    {scan, duplicate} = duplicate_setup(reads, reads)
    {:ok, view, _html} = live_compare(conn, scan)

    overlay = "#duplicate-compare-overlay-#{duplicate.id}"
    view |> element("#duplicate-compare-open-#{duplicate.id}") |> render_click()
    assert has_element?(view, overlay)

    view |> element("#duplicate-compare-exclude-#{duplicate.id}") |> render_click()

    refute has_element?(view, overlay)
    assert Ledger.list_flags(scan) == []

    page = scan.id |> Scans.get_scan_with_pages!() |> Map.fetch!(:pages) |> hd()
    assert page.excluded_at
    assert page.exclusion_reason == "duplicate"
  end

  defp duplicate_setup(earlier_reads, later_reads) do
    _earlier = read_scan(earlier_reads, "earlier.pdf")
    later = read_scan(later_reads, "later.pdf")
    duplicate = later |> Ledger.list_flags() |> Enum.find_value(& &1.duplicate)
    {later, duplicate}
  end

  defp read_scan(reads, name) do
    scan = scan_fixture(%{original_file_name: name, status: "reading"})
    :ok = Scans.record_reading(scan, reads)
    {:ok, scan} = Ledger.ingest_scan(Scans.get_scan_with_pages!(scan.id))
    scan
  end

  defp live_compare(conn, scan) do
    live_isolated(conn, ChathamsWeb.DuplicateCompareHost, session: %{"scan_id" => scan.id})
  end

  defp mark_count(html, mark) do
    html |> String.split(~s(data-mark="#{mark}")) |> length() |> Kernel.-(1)
  end

  defp three_price_boxes do
    [price_box(1, "1.00"), price_box(2, "2.00"), price_box(3, "3.00")]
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

  defp printed_row(number, sid, boxes) do
    %RowRead{
      number: number,
      kind: :printed,
      sid: sid,
      sid_source: :qr_code,
      cells: [],
      boxes: boxes
    }
  end

  defp price_box(number, amount) do
    %BoxRead{
      kind: :price_box,
      number: number,
      amount: Decimal.new(amount),
      characters: [%{char: "1", score: 0.99, x_px: 0}],
      score: 0.99,
      cuts: [],
      crop: <<1, 2, 3>>
    }
  end
end
