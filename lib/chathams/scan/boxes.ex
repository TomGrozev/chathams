defmodule Chathams.Scan.Boxes do
  @moduledoc """
  Finds the cell cuts of one row on a straightened page.

  The template gives each price box, cash paid box and sid cell rectangle in
  millimetres. A contour cell finder, at a fixed threshold in the 220 to 235
  range, looks near each template rectangle for the interior that the printed
  border encloses and snaps the cut to it. When it finds no interior, the cut
  stays on the template rectangle.

  Deliberately does not threshold the ink inside a cut, find glyphs, or read a
  value. It returns rectangles only.
  """

  @typedoc """
  One cut in pixels of the straightened page, with the box or cell it belongs
  to.
  """
  @type cut :: %{
          kind: :price_box | :cash_paid_box | :sid_cell,
          number: pos_integer(),
          x_px: non_neg_integer(),
          y_px: non_neg_integer(),
          width_px: pos_integer(),
          height_px: pos_integer()
        }

  @doc """
  Returns the cuts for row `row` of the straightened page `image`.

  `row` is 1 to `Chathams.Sheet.Template.rows_per_page/0`. Cuts come in
  reading order: price boxes 1 to 12, cash paid boxes 1 to 2, sid cells 1 to 7.

  Options:

    * `:threshold` - the fixed contour threshold, in 220..235. The build picks
      the default from the printed border ink.
  """
  @spec locate(image :: binary(), template :: module(), row :: pos_integer(), opts :: keyword()) ::
          [cut()]
  def locate(image, template, row, opts \\ []) when is_binary(image) and is_integer(row) do
    threshold = Keyword.get(opts, :threshold, 230)
    mat = Evision.imdecode(image, Evision.Constant.cv_IMREAD_GRAYSCALE())
    {height, width} = Evision.Mat.shape(mat)
    border = max(2, round(0.3 * width / template.page().width_mm))

    template.price_boxes(row)
    |> Enum.map(&{&1, :price_box, &1.box})
    |> Kernel.++(Enum.map(template.cash_paid_boxes(row), &{&1, :cash_paid_box, &1.box}))
    |> Kernel.++(Enum.map(template.sid_cells(row), &{&1, :sid_cell, &1.cell}))
    |> Enum.map(fn {rect, kind, number} ->
      expected = to_pixels(rect, template, width, height)
      cut = snap(mat, expected, threshold, border)
      Map.merge(cut, %{kind: kind, number: number})
    end)
  end

  defp to_pixels(rect, template, width, height) do
    page = template.page()

    %{
      x_px: round(rect.x_mm / page.width_mm * width),
      y_px: round(rect.y_mm / page.height_mm * height),
      width_px: max(1, round(rect.width_mm / page.width_mm * width)),
      height_px: max(1, round(rect.height_mm / page.height_mm * height))
    }
  end

  defp snap(mat, expected, threshold, border) do
    {height, width} = Evision.Mat.shape(mat)
    margin = 4
    x = max(0, expected.x_px - margin)
    y = max(0, expected.y_px - margin)
    w = min(expected.width_px + 2 * margin, width - x)
    h = min(expected.height_px + 2 * margin, height - y)

    region = Evision.Mat.roi(mat, {x, y, w, h})

    {_threshold, binary} =
      Evision.threshold(region, threshold, 255, Evision.Constant.cv_THRESH_BINARY_INV())

    {contours, _hierarchy} =
      Evision.findContours(
        binary,
        Evision.Constant.cv_RETR_EXTERNAL(),
        Evision.Constant.cv_CHAIN_APPROX_SIMPLE()
      )

    contours
    |> Enum.map(&Evision.boundingRect/1)
    |> Enum.map(fn {bx, by, bw, bh} ->
      %{x_px: x + bx, y_px: y + by, width_px: bw, height_px: bh}
    end)
    |> Enum.filter(&close_enough?(&1, expected))
    |> Enum.min_by(&distance(&1, expected), fn -> nil end)
    |> case do
      nil -> expected
      cut -> inset(cut, border)
    end
  end

  # The detected contour is the outside of the printed border. Step inside it
  # so the ink threshold sees paper and handwriting, not the border itself.
  defp inset(cut, border) do
    %{
      x_px: cut.x_px + border,
      y_px: cut.y_px + border,
      width_px: max(1, cut.width_px - 2 * border),
      height_px: max(1, cut.height_px - 2 * border)
    }
  end

  defp close_enough?(cut, expected) do
    cut.width_px >= expected.width_px * 0.5 and cut.width_px <= expected.width_px * 1.2 and
      cut.height_px >= expected.height_px * 0.5 and cut.height_px <= expected.height_px * 1.2
  end

  defp distance(a, b) do
    abs(a.x_px - b.x_px) + abs(a.y_px - b.y_px) + abs(a.width_px - b.width_px) +
      abs(a.height_px - b.height_px)
  end
end
