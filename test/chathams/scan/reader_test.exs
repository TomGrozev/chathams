defmodule Chathams.Scan.ReaderTest do
  use ExUnit.Case, async: true

  alias Chathams.Scan.{Cuts, Ink, Reader}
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
      cells: ScanFixtures.scan(cells: %{{1, 1} => "A", {1, 2} => "B", {1, 3} => "C"}),
      cut: ScanFixtures.scan(touching: %{{1, 1} => "12.5"}),
      penalty: ScanFixtures.scan(touching: %{{1, 1} => "12"}),
      speck: ScanFixtures.scan(amounts: %{{1, 1} => "2.50"}, specks: [{1, 2}]),
      edge: ScanFixtures.scan(edge_strokes: [{1, 1}]),
      slash: ScanFixtures.scan(slashes: [{1, 1}]),
      skew: ScanFixtures.scan(skew: 2.0, rows: @printed, amounts: %{{1, 1} => "2.50"}),
      missing: ScanFixtures.scan(missing_marker: 2),
      unreadable: ScanFixtures.scan(rows: @printed, unreadable_qr: [1])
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
    assert characters(first) == ["2", "5", "0"]
    assert Enum.all?(first.characters, &(&1.score > 0.9))

    assert Enum.map(first.characters, & &1.x_px) ==
             Enum.sort(Enum.map(first.characters, & &1.x_px))

    assert png?(first.crop)

    assert box(row, :price_box, 2).amount == Decimal.new("1.25")

    cash = box(row, :cash_paid_box, 1)
    assert cash.amount == Decimal.new("5.00")
    assert characters(cash) == ["5", "0", "0"]
  end

  test "reads a blank row's sid from its seven cells", %{pages: pages} do
    row = row(pages.cells, 1)

    assert row.kind == :blank
    assert row.sid == "ABC????"
    assert row.sid_source == :sid_cells

    assert Enum.map(row.cells, & &1.position) == [1, 2, 3, 4, 5, 6, 7]
    assert row.cells |> Enum.take(3) |> Enum.map(& &1.char) == ["A", "B", "C"]
    assert row.cells |> Enum.take(3) |> Enum.all?(&(&1.score > 0.8))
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

  test "cuts a joined pair at a column when the split wins", %{pages: pages} do
    box = box(row(pages.cut, 1), :price_box, 1)

    assert box.amount == Decimal.new("12.5")
    assert [cut] = box.cuts
    assert cut > 0
    assert characters(box) == ["1", "2", "5"]
    assert Enum.all?(box.characters, &(&1.score > 0.9))
  end

  test "the 0.30 cut penalty keeps a joined pair whole", %{pages: pages} do
    crop = pages.penalty |> row(1) |> box(:price_box, 1) |> Map.fetch!(:crop)
    ink = Ink.read(crop)

    [penalised] = Cuts.search([{:digits, ink}])
    assert penalised.cuts == []
    assert [%{char: "1"} = glyph] = penalised.glyphs
    assert glyph.score > 0.9

    [free] = Cuts.search([{:digits, ink}], cut_penalty: 0.0)
    assert [_cut] = free.cuts
    assert free.glyphs |> Enum.map(& &1.char) == ["1", "2"]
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
    assert png?(edge.crop)
  end

  test "reads a slash as one low-score glyph for review", %{pages: pages} do
    slash = box(row(pages.slash, 1), :price_box, 1)

    assert %Decimal{} = slash.amount
    assert [_glyph] = slash.characters
    assert hd(slash.characters).score < 0.9
    assert slash.cuts == []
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
