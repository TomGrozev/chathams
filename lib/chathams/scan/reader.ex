defmodule Chathams.Scan.Reader do
  @moduledoc """
  Reads an uploaded scan PDF into one page read per page.

  This is test seam 1 of the spec: the one public entry that the ledger turns
  into pages, rows, purchases and cash paid box reads. It holds no Ecto record
  and decides no flag.

  A page goes through these named steps, in order:

    1. `Chathams.Scan.Render.pages/2` renders every PDF page in greyscale at
       300 dpi.
    2. `Chathams.Scan.Markers.locate/2` finds the four ArUco markers, and
       `Chathams.Scan.Markers.straighten/3` maps the page onto the template.
    3. `Chathams.Scan.Boxes.locate/4` snaps each price box, cash paid box and
       sid cell cut to the printed interior, with the template rectangle as the
       fallback.
    4. `Chathams.Scan.Qr.read/3` reads the QR code of each printed row.
    5. `Chathams.Scan.Ink.read/1` thresholds each cut and keeps the components
       the spec allows.
    6. `Chathams.Scan.LineReader.read/2` reads each inked box and sid cell crop
       whole, restricted to the characters that kind of crop can hold.
    7. The reader marks a doubtful reading with score 0.0 and assembles
       `Chathams.Scan.PageRead`, `Chathams.Scan.RowRead`,
       `Chathams.Scan.BoxRead` and `Chathams.Scan.CellRead` structs.

  The reader deliberately does not store files, create records, compare scores
  with the review threshold or detect duplicates. The caller owns those.
  """

  alias Chathams.Scan.{
    Boxes,
    BoxRead,
    CellRead,
    Ink,
    LineReader,
    Markers,
    PageRead,
    Qr,
    Render,
    RowRead
  }

  # A line reading under this score goes to review. Chosen on 1,618 sample
  # crops.
  @min_score 0.95

  # A doubtful reading gets a score below every review threshold so the
  # existing review flag catches it.
  @doubtful_score 0.0

  @doc """
  Reads every page of `pdf` against the geometry in `template`.

  `template` is a module that exposes the millimetre geometry, such as
  `Chathams.Sheet.Template`. Returns one `PageRead` per page, in page order.

  A page whose four markers are not all found comes back with
  `status: :missing_markers` and no rows. That is a page read, not an error:
  the review screen offers Exclude page for it.

  Returns `{:error, reason}` when the PDF cannot be opened or rendered.
  """
  @spec read(pdf :: binary(), template :: module()) ::
          {:ok, [PageRead.t()]} | {:error, term()}
  def read(pdf, template \\ Chathams.Sheet.Template) when is_binary(pdf) do
    with {:ok, pages} <- Render.pages(pdf) do
      {:ok, Enum.map(pages, &read_page(&1, template))}
    end
  end

  defp read_page(page, template) do
    markers = Markers.locate(page.image, template)

    case Markers.straighten(page.image, markers, template) do
      {:error, :markers_not_found} ->
        %PageRead{
          number: page.number,
          status: :missing_markers,
          image: page.image,
          width_px: page.width_px,
          height_px: page.height_px,
          dpi: Render.dpi(),
          template: template,
          template_version: template.version(),
          markers: markers,
          rows: []
        }

      {:ok, image} ->
        read_straightened(page.number, image, markers, template)
    end
  end

  defp read_straightened(number, image, markers, template) do
    {width, height} = image_size(image)
    page_image = Image.open!(image)
    pixels = greyscale_pixels(image)
    rows = 1..template.rows_per_page() |> Enum.to_list()

    plans =
      Enum.map(rows, fn row ->
        cuts = Boxes.locate(image, template, row)
        kind = row_kind(cuts)
        box_cuts = Enum.filter(cuts, &(&1.kind != :sid_cell))
        cell_cuts = if kind == :blank, do: Enum.filter(cuts, &(&1.kind == :sid_cell)), else: []

        boxes = Enum.map(box_cuts, &read_box_cut(page_image, pixels, &1, width, height))
        cells = Enum.map(cell_cuts, &read_cell_cut(page_image, pixels, &1, width, height))

        qr = if kind == :printed, do: Qr.read(image, template, row), else: :unreadable

        %{row: row, kind: kind, boxes: boxes, cells: cells, qr: qr}
      end)

    %PageRead{
      number: number,
      status: :ok,
      image: image,
      width_px: width,
      height_px: height,
      dpi: Render.dpi(),
      template: template,
      template_version: template.version(),
      markers: markers,
      rows: Enum.map(plans, &row_read/1)
    }
  end

  # A box cut gets no crop when the component rules leave nothing, so an empty
  # framed box reads as empty with no crop. An inked box keeps its crop even
  # when the line reader finds no valid amount, so the ledger can tell it from
  # an empty box.
  defp read_box_cut(page_image, pixels, cut, width, height) do
    if ink?(pixels, cut) do
      crop = crop(page_image, cut, width, height)
      ink = Ink.read(crop)

      if ink.empty? and not ink.clipped? do
        %BoxRead{kind: cut.kind, number: cut.number}
      else
        read_amount(cut, crop, ink)
      end
    else
      %BoxRead{kind: cut.kind, number: cut.number}
    end
  end

  defp read_amount(cut, crop, ink) do
    result = LineReader.read(crop, :amount)
    amount = parse_amount(result.text)

    doubtful? =
      amount == nil or doubtful?(ink, result) or decimal_mismatch?(ink, result.text)

    score = if doubtful?, do: @doubtful_score, else: result.score

    %BoxRead{
      kind: cut.kind,
      number: cut.number,
      amount: amount,
      characters: characters(result.text, score),
      score: score,
      cuts: [],
      crop: crop
    }
  end

  # A sid cell is read whole, restricted to one sid character. A cell with no
  # ink is not read and keeps a nil char and score.
  defp read_cell_cut(page_image, pixels, cut, width, height) do
    crop = crop(page_image, cut, width, height)

    if ink?(pixels, cut) do
      ink = Ink.read(crop)

      if ink.empty? and not ink.clipped? do
        %CellRead{position: cut.number, crop: crop}
      else
        read_sid_char(cut, crop, ink)
      end
    else
      %CellRead{position: cut.number, crop: crop}
    end
  end

  defp read_sid_char(cut, crop, ink) do
    result = LineReader.read(crop, :sid_char)

    {char, one_char?} =
      case String.graphemes(result.text) do
        [char] -> {char, true}
        _ -> {"?", false}
      end

    score = if one_char? and not doubtful?(ink, result), do: result.score, else: @doubtful_score

    %CellRead{position: cut.number, char: char, score: score, crop: crop}
  end

  # A reading is doubtful when the line reader is unsure of the score or the
  # restriction, or the ink rules saw clipped handwriting.
  defp doubtful?(ink, result) do
    below_score?(result.score) or not result.agrees? or ink.clipped?
  end

  defp below_score?(nil), do: true
  defp below_score?(score), do: score < @min_score

  defp decimal_mismatch?(ink, text) do
    Enum.any?(ink.components, & &1.decimal_point?) != String.contains?(text, ".")
  end

  defp parse_amount(text) do
    case Decimal.parse(text) do
      {value, ""} -> value
      _ -> nil
    end
  end

  # One entry per character of the read text, each carrying the reading's
  # score: the line reader scores the whole line, not one character at a time.
  defp characters(text, score) do
    for char <- String.graphemes(text), do: %{char: char, score: score}
  end

  defp row_read(plan) do
    {sid, sid_source} =
      case plan.kind do
        :printed -> {printed_sid(plan.qr), :qr_code}
        :blank -> {Enum.map_join(plan.cells, "", &(&1.char || "?")), :sid_cells}
      end

    %RowRead{
      number: plan.row,
      kind: plan.kind,
      sid: sid,
      sid_source: sid_source,
      cells: plan.cells,
      boxes: plan.boxes
    }
  end

  defp printed_sid({:ok, sid}) do
    sid
    |> String.upcase()
    |> String.pad_trailing(7, "?")
    |> String.slice(0, 7)
  end

  defp printed_sid(:unreadable), do: "???????"

  # A blank row prints the seven sid cell borders; a printed row prints a QR
  # code, a name and a sid instead. Boxes.locate snaps a sid cell only when a
  # closed printed border of cell size lies within the snap margin, so a
  # majority of the seven cells finding one tells the two apart even when the
  # QR code is unreadable. The name slot is 7 mm high and the sid slot 4 mm,
  # under the 8 mm lower bound for a 10 mm cell, and the 14 mm QR is over the
  # 12 mm upper bound and overlaps only the first two cells.
  defp row_kind(cuts) do
    cells = Enum.filter(cuts, &(&1.kind == :sid_cell))

    if Enum.count(cells, & &1.snapped?) >= 4, do: :blank, else: :printed
  end

  defp crop(image, cut, width, height) do
    {x, y, w, h} = tile(cut, width, height)

    image
    |> Image.crop!(x, y, w, h)
    |> Image.write!(:memory, suffix: ".png")
  end

  # The cheapest test that a box holds anything: no crop, no Otsu, no
  # component walk. Ink under 8 px cannot survive the component rules anyway.
  defp ink?(pixels, cut) do
    {height, width} = Nx.shape(pixels)
    {x, y, w, h} = tile(cut, width, height)

    if w < 1 or h < 1 do
      false
    else
      pixels
      |> Nx.slice([y, x], [h, w])
      |> Nx.less(200)
      |> Nx.sum()
      |> Nx.to_number()
      |> Kernel.>=(8)
    end
  end

  defp tile(cut, width, height) do
    x = cut.x_px |> max(0) |> min(width - 1)
    y = cut.y_px |> max(0) |> min(height - 1)
    {x, y, min(cut.width_px, width - x), min(cut.height_px, height - y)}
  end

  defp image_size(image) do
    opened = Image.open!(image)
    {Image.width(opened), Image.height(opened)}
  end

  defp greyscale_pixels(image) do
    image
    |> Image.open!()
    |> Image.to_nx!()
    |> then(fn tensor ->
      if Nx.rank(tensor) == 3, do: Nx.squeeze(tensor, axes: [2]), else: tensor
    end)
  end
end
