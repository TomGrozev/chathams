defmodule Chathams.Scan.ReaderTest do
  use ExUnit.Case, async: true

  alias Chathams.Scan.{Boxes, Ink, LineReader, Reader}
  alias Chathams.ScanFixtures
  alias Chathams.Sheet.Template

  @blank List.duplicate(:blank, Template.rows_per_page() - 1)
  @printed [{:printed, "STF0001"} | @blank]

  setup_all do
    fixtures = [
      ordinary:
        ScanFixtures.scan(
          rows: @printed,
          amounts: %{{1, 1} => "2.50", {1, 2} => "1.25", {1, :cash, 1} => "5.00"}
        ),
      cells: ScanFixtures.scan(cells: %{{1, 1} => "0", {1, 2} => "1", {1, 3} => "2"}),
      cut: ScanFixtures.scan(touching: %{{1, 1} => "12.5"}),
      speck: ScanFixtures.scan(amounts: %{{1, 1} => "2.50"}, specks: [{1, 2}]),
      edge: ScanFixtures.scan(edge_strokes: [{1, 1}]),
      slash: ScanFixtures.scan(slashes: [{1, 1}]),
      decimal: ScanFixtures.scan(amounts: %{{1, 1} => "1.1"}),
      skew: ScanFixtures.scan(skew: 2.0, rows: @printed, amounts: %{{1, 1} => "2.50"}),
      missing: ScanFixtures.scan(missing_marker: 2),
      unreadable: ScanFixtures.scan(rows: @printed, unreadable_qr: [1]),
      offset:
        ScanFixtures.scan(
          rows: [{:printed, "STF0001"} | List.duplicate(:blank, 7)],
          amounts: %{{1, 1} => "2.50", {1, 2} => "10.50"},
          cells: %{{2, 1} => "1", {2, 7} => "7"},
          offset_mm: 1.0
        ),
      clipped: ScanFixtures.scan(rows: @printed, clipped: %{{1, 1} => "2.50"}),
      framed: ScanFixtures.scan(rows: @printed, thick_borders: [{1, 1}]),
      joined:
        ScanFixtures.scan(
          rows: @printed,
          clipped: %{{1, 1} => "5"},
          thick_borders: [{1, 1}]
        )
    ]

    pages =
      Map.new(fixtures, fn {name, pdf} ->
        assert {:ok, [page]} = Reader.read(pdf)
        {name, page}
      end)

    {:ok, pages: pages}
  end

  test "reads a printed row and its amounts", %{pages: pages} do
    page = pages.ordinary
    row = row(page, 1)

    assert page.status == :ok
    assert page.number == 1
    assert page.dpi == 300
    assert page.template == Template
    assert page.template_version == Template.version()
    assert page.markers |> Enum.map(& &1.id) == [0, 1, 2, 3]
    assert png?(page.image)
    assert image_size(page.image) == {page.width_px, page.height_px}
    assert length(page.rows) == Template.rows_per_page()

    assert row.kind == :printed
    assert row.sid == "STF0001"
    assert row.sid_source == :qr_code

    first = box(row, :price_box, 1)
    assert first.amount == Decimal.new("2.50")
    assert first.cuts == []
    assert characters(first) == ["2", ".", "5", "0"]
    # The line reader scored this fixture under 0.95, so it goes to review.
    assert first.score == 0.0
    assert Enum.all?(first.characters, &(&1.score == 0.0))
    assert png?(first.crop)

    assert box(row, :price_box, 2).amount == Decimal.new("1.25")

    cash = box(row, :cash_paid_box, 1)
    assert cash.amount == Decimal.new("5.00")
    assert characters(cash) == ["5", ".", "0", "0"]
    assert cash.score > 0.9
    assert Enum.all?(cash.characters, &(&1.score > 0.9))
    assert cash.cuts == []
  end

  test "reads a blank row's sid from its seven cells", %{pages: pages} do
    row = row(pages.cells, 1)

    assert row.kind == :blank
    assert row.sid == "012????"
    assert row.sid_source == :sid_cells

    assert Enum.map(row.cells, & &1.position) == [1, 2, 3, 4, 5, 6, 7]
    assert row.cells |> Enum.take(3) |> Enum.map(& &1.char) == ["0", "1", "2"]
    assert row.cells |> Enum.take(3) |> Enum.all?(&(&1.score > 0.9))
    assert row.cells |> Enum.drop(3) |> Enum.map(& &1.char) == [nil, nil, nil, nil]
    assert row.cells |> Enum.drop(3) |> Enum.map(& &1.score) == [nil, nil, nil, nil]
    assert Enum.all?(row.cells, &png?(&1.crop))
  end

  test "gives an empty box no amount and no crop", %{pages: pages} do
    box = box(row(pages.ordinary, 1), :price_box, 3)

    assert box.amount == nil
    assert box.characters == []
    assert box.score == nil
    assert box.cuts == []
    assert box.crop == nil
  end

  test "reads a joined pair whole", %{pages: pages} do
    box = box(row(pages.cut, 1), :price_box, 1)

    assert box.amount == Decimal.new("12.5")
    assert box.cuts == []
    assert characters(box) == ["1", "2", ".", "5"]
    assert box.score == 0.0
    assert Enum.all?(box.characters, &(&1.score == 0.0))
  end

  test "drops a component under the 8 px rule", %{pages: pages} do
    row = row(pages.speck, 1)

    assert box(row, :price_box, 1).amount == Decimal.new("2.50")

    speck = box(row, :price_box, 2)
    assert speck.amount == nil
    assert speck.characters == []
    assert speck.crop == nil
  end

  test "drops a component that touches the crop edge", %{pages: pages} do
    edge = box(row(pages.edge, 1), :price_box, 1)

    assert edge.amount == nil
    assert edge.characters == []
    assert edge.score == nil
    assert edge.crop == nil
  end

  test "a digit joined to a border frame is not silent", %{pages: pages} do
    box = box(row(pages.joined, 1), :price_box, 1)

    assert png?(box.crop)
    ink = Ink.read(box.crop)
    assert ink.clipped?
    assert box.amount == Decimal.new("5")
    assert box.score == 0.0
    assert Enum.all?(box.characters, &(&1.score == 0.0))
  end

  test "an empty framed box stays empty", %{pages: pages} do
    box = box(row(pages.framed, 1), :price_box, 1)

    assert box.amount == nil
    assert box.characters == []
    assert box.score == nil
    assert box.crop == nil
  end

  test "treats a decimal point the line reader missed as doubtful", %{pages: pages} do
    box = box(row(pages.decimal, 1), :price_box, 1)

    result = LineReader.read(box.crop, :amount)
    assert result.text == "11"
    assert result.score >= 0.95
    assert result.agrees?

    ink = Ink.read(box.crop)
    assert Enum.any?(ink.components, & &1.decimal_point?)
    refute String.contains?(box.characters |> Enum.map_join("", & &1.char), ".")

    assert box.amount == Decimal.new("11")
    assert box.score == 0.0
    assert characters(box) == ["1", "1"]
    assert Enum.all?(box.characters, &(&1.score == 0.0))
  end

  test "keeps the crop of an unreadable inked box", %{pages: pages} do
    box = box(row(pages.slash, 1), :price_box, 1)

    assert png?(box.crop)
    refute Ink.read(box.crop).empty?
    assert LineReader.read(box.crop, :amount).text == ""
    assert box.amount == nil
    assert box.score == 0.0
    assert box.characters == []
    assert box.cuts == []
  end

  test "reads a crooked page", %{pages: pages} do
    page = pages.skew
    row = row(page, 1)

    assert page.status == :ok
    assert page.markers |> Enum.map(& &1.id) == [0, 1, 2, 3]
    assert row.kind == :printed
    assert row.sid == "STF0001"
    assert box(row, :price_box, 1).amount == Decimal.new("2.50")
  end

  test "reads boxes and cells with a 1 mm border offset", %{pages: pages} do
    page = pages.offset

    assert row(page, 1).kind == :printed
    assert box(row(page, 1), :price_box, 1).amount == Decimal.new("2.50")
    assert box(row(page, 1), :price_box, 2).amount == Decimal.new("10.50")

    assert row(page, 2).kind == :blank
    assert row(page, 2).sid == "1?????7"
    assert row(page, 2).cells |> Enum.reject(&is_nil(&1.char)) |> Enum.all?(&(&1.score > 0.9))
  end

  test "keeps a printed row printed with a 1 mm border offset", %{pages: pages} do
    page = pages.offset
    row = row(page, 1)

    assert row.kind == :printed
    assert row.sid == "STF0001"
    assert row.sid_source == :qr_code
  end

  test "sends a box with a clipped last digit to review", %{pages: pages} do
    box = box(row(pages.clipped, 1), :price_box, 1)

    assert Ink.read(box.crop).clipped?
    assert %Decimal{} = box.amount
    assert box.score == 0.0
    assert characters(box) == ["2", ".", "5", "6"]
    assert Enum.all?(box.characters, &(&1.score == 0.0))
    assert png?(box.crop)
  end

  test "marks ink in the outer margin doubtful and keeps the full cut", %{pages: pages} do
    page = pages.clipped
    box = box(row(page, 1), :price_box, 1)

    cut =
      page.image
      |> Boxes.locate(Template, 1)
      |> Enum.find(&(&1.kind == :price_box and &1.number == 1))

    {width, height} = image_size(box.crop)
    assert {width, height} == {cut.width_px, cut.height_px}

    ink = Ink.read(box.crop)
    assert ink.clipped?
    assert Enum.any?(ink.components, &(&1.x_px + &1.width_px == width))
    assert box.score == 0.0
  end

  test "reports a page that is missing a marker", %{pages: pages} do
    page = pages.missing

    assert page.status == :missing_markers
    assert page.rows == []
    assert page.markers |> Enum.map(& &1.id) == [0, 1, 3]
    assert png?(page.image)
    assert page.width_px > 0
    assert page.height_px > 0
    assert page.template_version == Template.version()
  end

  test "reports an unreadable QR code instead of a sid", %{pages: pages} do
    row = row(pages.unreadable, 1)

    assert row.kind == :printed
    assert row.sid == "???????"
    assert row.sid_source == :qr_code
    assert box(row, :price_box, 1).amount == nil
  end

  defp row(page, number), do: Enum.at(page.rows, number - 1)

  defp box(row, kind, number) do
    Enum.find(row.boxes, &(&1.kind == kind and &1.number == number))
  end

  defp characters(box), do: Enum.map(box.characters, & &1.char)

  defp png?(<<137, 80, 78, 71, 13, 10, 26, 10, _::binary>>), do: true
  defp png?(_other), do: false

  defp image_size(image) do
    opened = Image.open!(image)
    {Image.width(opened), Image.height(opened)}
  end
end
