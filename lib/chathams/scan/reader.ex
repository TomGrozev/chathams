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
    6. `Chathams.Scan.Cuts.search/2` chooses the glyph cuts and makes one
       batched `Chathams.Scan.Cnn` call per head for the whole page.
    7. The reader assembles `Chathams.Scan.PageRead`, `Chathams.Scan.RowRead`,
       `Chathams.Scan.BoxRead` and `Chathams.Scan.CellRead` structs.

  The reader deliberately does not store files, create records, compare scores
  with the review threshold or detect duplicates. The caller owns those.
  """

  alias Chathams.Scan.{
    Boxes,
    BoxRead,
    CellRead,
    Cuts,
    Ink,
    Markers,
    PageRead,
    Qr,
    Render,
    RowRead
  }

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
        kind = row_kind(pixels, template, row)
        cuts = Boxes.locate(image, template, row)
        box_cuts = Enum.filter(cuts, &(&1.kind != :sid_cell))
        cell_cuts = if kind == :blank, do: Enum.filter(cuts, &(&1.kind == :sid_cell)), else: []

        boxes = Enum.map(box_cuts, &read_box_cut(page_image, pixels, &1, width, height))
        cells = Enum.map(cell_cuts, &read_cell_cut(page_image, pixels, &1, width, height))

        qr = if kind == :printed, do: Qr.read(image, template, row), else: :unreadable

        %{row: row, kind: kind, boxes: boxes, cells: cells, qr: qr}
      end)

    items =
      Enum.flat_map(plans, fn plan ->
        Enum.map(plan.boxes, fn {_cut, _crop, ink} -> {:digits, ink} end) ++
          Enum.map(plan.cells, fn {_cut, _crop, ink} -> {:alphanumeric, ink} end)
      end)

    results = Cuts.search(items)
    {plans, _rest} = attach_results(plans, results)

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
      rows: Enum.map(plans, &row_read(&1, template))
    }
  end

  # A box cut gets no crop when it holds no ink, so the blank box stays cheap
  # to read.
  defp read_box_cut(page_image, pixels, cut, width, height) do
    if ink?(pixels, cut) do
      crop = crop(page_image, cut, width, height)
      {cut, crop, Ink.read(crop)}
    else
      {cut, nil, %Ink{}}
    end
  end

  defp read_cell_cut(page_image, pixels, cut, width, height) do
    crop = crop(page_image, cut, width, height)
    {cut, crop, if(ink?(pixels, cut), do: Ink.read(crop), else: %Ink{})}
  end

  # Walks the flat result list back onto the boxes and cells that produced it,
  # keeping each row's order.
  defp attach_results(plans, results) do
    {plans, rest} =
      Enum.map_reduce(plans, results, fn plan, rest ->
        {boxes, rest} = take_results(plan.boxes, rest)
        {cells, rest} = take_results(plan.cells, rest)
        {%{plan | boxes: boxes, cells: cells}, rest}
      end)

    {plans, rest}
  end

  defp take_results(entries, results) do
    {entries, rest} =
      Enum.map_reduce(entries, results, fn {cut, crop, ink}, [result | rest] ->
        {{cut, crop, ink, result}, rest}
      end)

    {entries, rest}
  end

  defp row_read(plan, _template) do
    cells = Enum.map(plan.cells, &cell_read/1)
    boxes = Enum.map(plan.boxes, &box_read/1)

    {sid, sid_source} =
      case plan.kind do
        :printed -> {printed_sid(plan.qr), :qr_code}
        :blank -> {Enum.map_join(cells, "", &(&1.char || "?")), :sid_cells}
      end

    %RowRead{
      number: plan.row,
      kind: plan.kind,
      sid: sid,
      sid_source: sid_source,
      cells: cells,
      boxes: boxes
    }
  end

  defp printed_sid({:ok, sid}) do
    sid
    |> String.upcase()
    |> String.pad_trailing(7, "?")
    |> String.slice(0, 7)
  end

  defp printed_sid(:unreadable), do: "???????"

  defp cell_read({cut, crop, _ink, result}) do
    {char, score} =
      case result.glyphs do
        [] -> {nil, nil}
        glyphs -> glyphs |> Enum.max_by(& &1.score) |> then(&{&1.char, &1.score})
      end

    %CellRead{position: cut.number, char: char, score: score, crop: crop}
  end

  defp box_read({cut, crop, ink, result}) do
    %BoxRead{
      kind: cut.kind,
      number: cut.number,
      amount: amount(ink, result),
      characters: result.glyphs,
      score: result.score,
      cuts: result.cuts,
      crop: crop
    }
  end

  # The decimal component is deliberately absent from the recognition, so the
  # reader places it back between the glyphs by its x position.
  defp amount(ink, result) do
    if ink.empty? do
      nil
    else
      dots = for component <- ink.components, component.decimal_point?, do: {component.x_px, "."}

      text =
        (Enum.map(result.glyphs, &{&1.x_px, &1.char}) ++ dots)
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.map_join(&elem(&1, 1))

      case Decimal.parse(text) do
        {value, ""} -> value
        _ -> nil
      end
    end
  end

  # A blank row prints the seven sid cell borders; a printed row prints a QR
  # code, a name and a sid instead. The top border of the last cell tells the
  # two apart even when the QR code is unreadable.
  defp row_kind(pixels, template, row) do
    rect = template.sid_cells(row) |> List.last()
    page = template.page()
    {height, width} = Nx.shape(pixels)

    x = round(rect.x_mm / page.width_mm * width)
    y = round(rect.y_mm / page.height_mm * height)
    w = round(rect.width_mm / page.width_mm * width)

    band = Nx.slice(pixels, [y + 1, x + 4], [3, max(1, w - 8)])
    dark = Nx.sum(Nx.less(band, 200)) |> Nx.to_number()
    if dark / (3 * max(1, w - 8)) > 0.4, do: :blank, else: :printed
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
