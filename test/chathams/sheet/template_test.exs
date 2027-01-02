defmodule Chathams.Sheet.TemplateTest do
  use ExUnit.Case, async: true

  alias Chathams.Sheet.Template

  test "the page is A4 landscape in millimetres" do
    assert %{width_mm: 297.0, height_mm: 210.0, orientation: :landscape} = Template.page()
    assert Template.rows_per_page() == 8
  end

  test "the four ArUco markers sit in the corners with ids 0 to 3" do
    markers = Template.markers()

    assert Enum.map(markers, & &1.id) == [0, 1, 2, 3]
    assert Enum.all?(markers, &(&1.width_mm == 10.0 and &1.height_mm == 10.0))
    assert Enum.all?(markers, &inside_page?/1)

    assert %{x_mm: 7.0, y_mm: 7.0} = Enum.at(markers, 0)
    assert %{x_mm: 280.0, y_mm: 7.0} = Enum.at(markers, 1)
    assert %{x_mm: 280.0, y_mm: 193.0} = Enum.at(markers, 2)
    assert %{x_mm: 7.0, y_mm: 193.0} = Enum.at(markers, 3)
  end

  test "eight row bands run down the page" do
    bands = Template.row_bands()

    assert Enum.map(bands, & &1.row) == Enum.to_list(1..8)
    assert Enum.all?(bands, &inside_page?/1)
    assert List.first(bands).y_mm == 34.0
    assert List.last(bands).y_mm == 170.5
  end

  test "every row has twelve price boxes and two cash paid boxes" do
    for row <- 1..8 do
      assert Enum.map(Template.price_boxes(row), & &1.box) == Enum.to_list(1..12)
      assert Enum.map(Template.cash_paid_boxes(row), & &1.box) == [1, 2]

      assert Enum.all?(
               Template.price_boxes(row) ++ Template.cash_paid_boxes(row),
               &inside_page?/1
             )
    end
  end

  test "a blank row has seven sid cells" do
    cells = Template.sid_cells(1)

    assert Enum.map(cells, & &1.cell) == Enum.to_list(1..7)
    assert Enum.all?(cells, &inside_page?/1)
    assert Enum.all?(cells, &(&1.width_mm == 8.0 and &1.height_mm == 10.0))
  end

  test "a printed row has a QR code, a name area and a sid area" do
    for row <- 1..8 do
      assert Enum.all?(
               [Template.qr_code(row), Template.name_slot(row), Template.sid_slot(row)],
               &inside_page?/1
             )
    end
  end

  test "every printed rectangle is inside the page and no two share space" do
    rects =
      (Template.rectangles() ++
         Template.row_rectangles(1, :staff) ++ Template.row_rectangles(2, :blank))
      |> Enum.uniq()

    assert Enum.all?(rects, &inside_page?/1)
    assert_disjoint(rects)
  end

  defp inside_page?(rect) do
    x = rect.x_mm
    y = rect.y_mm
    width = rect.width_mm
    height = rect.height_mm

    x >= 0.0 and y >= 0.0 and x + width <= 297.0 + 0.001 and y + height <= 210.0 + 0.001
  end

  defp assert_disjoint(rects) do
    rects
    |> Enum.with_index()
    |> Enum.each(fn {a, index} ->
      for b <- Enum.drop(rects, index + 1) do
        refute overlap?(a, b),
               "#{inspect(a)} overlaps #{inspect(b)}"
      end
    end)
  end

  defp overlap?(a, b) do
    a.x_mm < b.x_mm + b.width_mm - 0.001 and
      b.x_mm < a.x_mm + a.width_mm - 0.001 and
      a.y_mm < b.y_mm + b.height_mm - 0.001 and
      b.y_mm < a.y_mm + a.height_mm - 0.001
  end
end
