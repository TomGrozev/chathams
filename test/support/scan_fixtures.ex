defmodule Chathams.ScanFixtures do
  @moduledoc """
  Builds synthetic scan PDFs from the real sheet template.

  The page is drawn in memory at 300 dpi: the four ArUco markers, the printed
  box and cell borders, QR codes for printed rows, and EMNIST test glyphs for
  handwriting. The image is embedded in a one-page PDF, so the tests exercise
  the same render and read path as an upload and no real scan is committed.

  The page is drawn as raw greyscale bytes, one binary per scan line, because
  a full-page tensor copy per pasted rectangle costs the fixtures far more
  than the read they set up.

  Options:

    * `:rows` - eight entries, `:blank` or `{:printed, sid}`. Default all blank.
    * `:amounts` - `%{{row, box} => text}` for price boxes, and
      `%{{row, :cash, box} => text}` for cash paid boxes.
    * `:touching` - `%{place => text}`, drawn as one connected ink blob: the
      glyphs sit two pixels apart and a bridge joins them.
    * `:cells` - `%{{row, cell} => char}` for the sid cells of blank rows.
    * `:specks` - places that get a 2 x 2 px component, under the 8 px rule.
    * `:edge_strokes` - places that get a stroke lying on the crop's left edge.
    * `:slashes` - places that get a diagonal stroke clear of every edge.
    * `:offset_mm` - shifts box and cell borders, and the handwriting drawn in
      them, by this many millimetres (or `{dx, dy}`). QR codes stay on the
      template.
    * `:clipped` - `%{place => text}` drawn right-aligned to the box border, so
      the last glyph is clipped by the crop's right edge.
    * `:thick_borders` - places whose printed border is drawn thick enough to
      leave a border frame inside the snapped crop.
    * `:missing_marker` - an ArUco id to leave off the page.
    * `:skew` - rotation in degrees applied to the finished page.
    * `:unreadable_qr` - row numbers whose QR code is replaced by noise.

  A place is `{row, box}` or `{row, :cash, box}`.
  """

  alias Chathams.EmnistFixtures
  alias Chathams.Sheet.Template

  @scale 300 / 25.4
  @width round(297.0 * @scale)
  @height round(210.0 * @scale)
  @border 176
  @stroke 3
  @frame_stroke 5
  @marker_cell 19
  @marker_size 6 * @marker_cell
  @text_margin 10
  @glyph_gap 4
  @dot_size 7

  @doc "Returns the bytes of a one-page scan PDF."
  @spec scan(keyword()) :: binary()
  def scan(opts \\ []) do
    rows = Keyword.get(opts, :rows, List.duplicate(:blank, Template.rows_per_page()))
    amounts = Keyword.get(opts, :amounts, %{})
    touching = Keyword.get(opts, :touching, %{})
    cells = Keyword.get(opts, :cells, %{})
    missing = Keyword.get(opts, :missing_marker)
    skew = Keyword.get(opts, :skew, 0.0)
    unreadable = Keyword.get(opts, :unreadable_qr, [])
    offset = offset(Keyword.get(opts, :offset_mm, 0.0))
    clipped = Keyword.get(opts, :clipped, %{})
    thick = Keyword.get(opts, :thick_borders, [])

    page =
      blank_page()
      |> draw_markers(missing)
      |> draw_rows(rows, unreadable, offset, thick)
      |> draw_amounts(amounts, offset)
      |> draw_touching(touching, offset)
      |> draw_cells(rows, cells, offset)
      |> draw_clipped(clipped, offset)
      |> draw_specks(Keyword.get(opts, :specks, []))
      |> draw_edge_strokes(Keyword.get(opts, :edge_strokes, []))
      |> draw_slashes(Keyword.get(opts, :slashes, []))
      |> skew(skew)

    pdf(page)
  end

  # One binary per scan line. `List.duplicate/2` shares the row binary, and a
  # paste only copies the rows it touches.
  defp blank_page do
    List.duplicate(:binary.copy(<<255>>, @width), @height)
  end

  defp draw_markers(page, missing) do
    Enum.reduce(Template.markers(), page, fn marker, page ->
      if marker.id == missing do
        page
      else
        {x, y, w, h} = rect_px(marker)
        # One raster cell per bitmap cell, centred on the template square. No
        # resampling: a resized marker loses the exact border and bit cells
        # that the detector uses to decode it.
        paste(
          page,
          marker_bitmap(marker.id),
          @marker_size,
          @marker_size,
          x + div(w - @marker_size, 2),
          y + div(h - @marker_size, 2)
        )
      end
    end)
  end

  # A black border with the template's 4x4 data bits inside, a 1 drawn white,
  # which is how the printed SVG draws them.
  defp marker_bitmap(id) do
    bits = Template.marker_bits(id)

    for row <- 0..5, into: <<>> do
      for column <- 0..5, into: <<>> do
        :binary.copy(marker_pixel(bits, row, column), @marker_cell)
      end
    end
    |> then(fn rows ->
      for <<row::binary-size(@marker_size) <- rows>>,
        into: <<>>,
        do: :binary.copy(row, @marker_cell)
    end)
  end

  # Only the inner 4x4 cells carry data; the border stays black.
  defp marker_pixel(bits, row, column) do
    if marker_white?(bits, row, column), do: <<255>>, else: <<0>>
  end

  defp marker_white?(bits, row, column) do
    row in 1..4 and column in 1..4 and
      bits |> Enum.at(row - 1) |> String.at(column - 1) == "1"
  end

  defp draw_rows(page, rows, unreadable, offset, thick) do
    rows
    |> Enum.with_index(1)
    |> Enum.reduce(page, fn {row, number}, page ->
      draw_row(page, row, number, unreadable, offset, thick)
    end)
  end

  defp draw_row(page, row, number, unreadable, offset, thick) do
    page =
      Enum.reduce(
        Template.price_boxes(number) ++ Template.cash_paid_boxes(number),
        page,
        fn rect, page ->
          stroke = if box_place(rect) in thick, do: @frame_stroke, else: @stroke
          border(page, offset_rect(rect, offset), stroke)
        end
      )

    case row do
      :blank ->
        Enum.reduce(Template.sid_cells(number), page, fn rect, page ->
          border(page, offset_rect(rect, offset))
        end)

      {:printed, sid} ->
        if number in unreadable do
          noise(page, Template.qr_code(number))
        else
          draw_qr(page, number, sid)
        end
    end
  end

  defp draw_qr(page, row, sid) do
    image =
      sid
      |> EQRCode.encode(:m)
      |> EQRCode.svg()
      |> Image.open!()

    {x, y, w, _h} = rect_px(Template.qr_code(row))
    inset = 2

    {qr, qr_height, qr_width} =
      image
      |> Image.resize!((w - 2 * inset) / Image.width(image))
      |> grey_bytes()

    paste(page, qr, qr_width, qr_height, x + inset, y + inset)
  end

  defp noise(page, rect) do
    {x, y, w, h} = rect_px(rect)
    {x, y, w, h} = {x + 2, y + 2, w - 4, h - 4}

    pattern =
      for row <- 0..(h - 1), column <- 0..(w - 1) do
        if rem(row * 7 + column * 13, 3) == 0, do: 0, else: 255
      end

    paste(page, :binary.list_to_bin(pattern), w, h, x, y)
  end

  defp draw_amounts(page, amounts, offset) do
    Enum.reduce(amounts, page, fn {place, text}, page ->
      draw_text(page, offset_rect(box_rect(place), offset), text, 0)
    end)
  end

  defp draw_touching(page, touching, offset) do
    Enum.reduce(touching, page, fn {place, text}, page ->
      draw_text(page, offset_rect(box_rect(place), offset), text, 2)
    end)
  end

  defp draw_clipped(page, clipped, offset) do
    Enum.reduce(clipped, page, fn {place, text}, page ->
      draw_text(page, offset_rect(box_rect(place), offset), text, 0, :right)
    end)
  end

  # Lays `text` out left to right, scaled so the whole line stays inside the
  # printed box. Equal slots would not do: glyph ink widths vary, so a wide
  # glyph beside a narrow one would spill out of an equal slot and past the
  # border, where the reader's inset cut drops it.
  #
  # `gap` is the space between glyphs; a non-zero gap also gets a two-pixel
  # bridge, so neighbouring glyphs are one component. A decimal point between
  # two glyphs keeps them apart: the pair either side of the dot is not
  # neighbourly and gets no bridge across it.
  defp draw_text(page, rect, text, gap), do: draw_text(page, rect, text, gap, :centre)

  defp draw_text(page, rect, text, gap, align) do
    {x, y, w, h} = rect_px(rect)
    specs = specs(text)
    separation = if gap > 0, do: gap, else: @glyph_gap
    height = fitted_height(specs, w - 2 * @text_margin, round(h * 0.55), separation)
    widths = Enum.map(specs, &spec_width(&1, height))
    total = Enum.sum(widths) + separation * (length(specs) - 1)
    top = y + div(h - height, 2)
    left = text_left(align, x, w, total)

    {page, spans, _left} =
      Enum.zip(specs, widths)
      |> Enum.with_index()
      |> Enum.reduce({page, [], left}, fn
        {{:dot, width}, _index}, {page, spans, left} ->
          {draw_dot(page, left, top + height), spans, left + width + separation}

        {{{:glyph, char}, _width}, index}, {page, spans, left} ->
          {glyph, width} = glyph(char, height)

          span = %{index: index, x: left, y: top, bitmap: glyph, width: width, height: height}

          {paste(page, glyph, width, height, left, top), [span | spans],
           left + width + separation}
      end)

    if gap > 0 do
      spans
      |> Enum.reverse()
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.reduce(page, fn
        [first, second], page when second.index == first.index + 1 ->
          join(page, first, second)

        _not_neighbours, page ->
          page
      end)
    else
      page
    end
  end

  # Draws a short stroke between two glyphs' nearest ink, so a pair is one
  # 8-connected component the way a joined hand-written pair is. A fixed
  # bridge row would miss the ink of one glyph or the other.
  defp join(page, first, second) do
    {from_x, from_y} = first |> ink_points() |> Enum.max_by(&elem(&1, 0))
    {to_x, to_y} = second |> ink_points() |> Enum.min_by(&elem(&1, 0))

    draw_line(
      page,
      {first.x + from_x, first.y + from_y},
      {second.x + to_x, second.y + to_y}
    )
  end

  defp ink_points(span) do
    for index <- 0..(span.width * span.height - 1), :binary.at(span.bitmap, index) == 0 do
      {rem(index, span.width), div(index, span.width)}
    end
  end

  # The tallest drawing whose glyphs still leave `@text_margin` of paper on
  # each side. Rounding can push a line over by a pixel or two, so the fit is
  # checked against the laid-out widths rather than trusted.
  defp fitted_height(specs, available, cap, separation) do
    fixed = Enum.count(specs, &(&1 == :dot)) * @dot_size + separation * (length(specs) - 1)
    ratios = for {:glyph, char} <- specs, do: ratio(char)
    fit = if ratios == [], do: cap, else: floor((available - fixed) / Enum.sum(ratios))

    fit
    |> min(cap)
    |> max(1)
    |> fit_width(specs, available, separation)
  end

  defp fit_width(height, specs, available, separation) when height > 1 do
    if line_width(specs, height, separation) <= available do
      height
    else
      fit_width(height - 1, specs, available, separation)
    end
  end

  defp fit_width(_height, _specs, _available, _separation), do: 1

  defp line_width(specs, height, separation) do
    Enum.sum(Enum.map(specs, &spec_width(&1, height))) + separation * (length(specs) - 1)
  end

  defp spec_width(:dot, _height), do: @dot_size
  defp spec_width({:glyph, char}, height), do: max(1, round(ratio(char) * height))

  defp draw_cells(page, rows, cells, offset) do
    rows
    |> Enum.with_index(1)
    |> Enum.reduce(page, fn {row, number}, page ->
      draw_row_cells(page, row, number, cells, offset)
    end)
  end

  defp draw_row_cells(page, :blank, number, cells, offset) do
    cells
    |> Enum.filter(fn {{cell_row, _cell}, _char} -> cell_row == number end)
    |> Enum.reduce(page, fn {{_row, cell}, char}, page ->
      draw_cell(page, number, cell, char, offset)
    end)
  end

  defp draw_row_cells(page, _row, _number, _cells, _offset), do: page

  defp draw_cell(page, number, cell, char, offset) do
    rect = Enum.at(Template.sid_cells(number), cell - 1) |> offset_rect(offset)
    {x, y, w, h} = rect_px(rect)

    height = fitted_height([{:glyph, char}], w - 2 * @text_margin, round(h * 0.65), @glyph_gap)
    {glyph, width} = glyph(char, height)
    paste(page, glyph, width, height, x + div(w - width, 2), y + div(h - height, 2))
  end

  defp draw_specks(page, places) do
    Enum.reduce(places, page, fn place, page ->
      {x, y, w, h} = rect_px(box_rect(place))
      paste(page, <<0, 0, 0, 0>>, 2, 2, x + div(w, 2), y + div(h, 2))
    end)
  end

  # The reader insets every cut by 0.3 mm, which is four pixels at 300 dpi. A
  # stroke on that inset edge is inside the crop but touches its border, so the
  # component rules drop it.
  defp draw_edge_strokes(page, places) do
    Enum.reduce(places, page, fn place, page ->
      {x, y, _w, h} = rect_px(box_rect(place))
      height = h - 16
      stroke = :binary.copy(<<0>>, 2 * height)
      paste(page, stroke, 2, height, x + 4, y + 8)
    end)
  end

  defp draw_slashes(page, places) do
    Enum.reduce(places, page, fn place, page ->
      {x, y, w, h} = rect_px(box_rect(place))
      draw_line(page, {x + 8, y + 8}, {x + w - 9, y + h - 9})
    end)
  end

  defp draw_line(page, {x0, y0}, {x1, y1}) do
    steps = max(abs(x1 - x0), abs(y1 - y0))

    0..steps
    |> Enum.reduce(page, fn step, page ->
      x = x0 + round((x1 - x0) * step / steps)
      y = y0 + round((y1 - y0) * step / steps)
      paste(page, <<0, 0, 0, 0>>, 2, 2, x, y)
    end)
  end

  defp box_rect({row, :cash, box}), do: Enum.at(Template.cash_paid_boxes(row), box - 1)
  defp box_rect({row, box}), do: Enum.at(Template.price_boxes(row), box - 1)

  defp text_left(:right, x, w, total), do: x + w - total + 4
  defp text_left(:centre, x, w, total), do: x + div(w - total, 2)

  defp offset({_dx, _dy} = offset), do: offset
  defp offset(mm) when is_number(mm), do: {mm, mm}

  defp offset_rect(rect, {dx, dy}) when dx == 0 and dy == 0, do: rect
  defp offset_rect(rect, {dx, dy}), do: %{rect | x_mm: rect.x_mm + dx, y_mm: rect.y_mm + dy}

  defp specs(text) do
    text
    |> String.graphemes()
    |> Enum.flat_map(fn
      "." -> [:dot]
      char -> [{:glyph, char}]
    end)
  end

  # One EMNIST test glyph as black ink on white, resized to `height`.
  #
  # `EmnistFixtures.glyphs/1` returns the glyph upright, which is the
  # orientation the fixture drawings use, so it is drawn without another
  # transpose.
  defp glyph(char, height) do
    {ink, source_rows, source_columns} = glyph_ink(char)
    width = max(1, round(source_columns * height / source_rows))
    {resize_nearest(ink, source_rows, source_columns, height, width), width}
  end

  # Width over height of the glyph's ink, used to size a line before drawing.
  defp ratio(char) do
    {_top, _left, rows, columns} = char |> glyph_source() |> ink_bounds()
    columns / rows
  end

  defp glyph_ink(char) do
    source = glyph_source(char)
    {top, left, rows, columns} = ink_bounds(source)

    ink =
      source
      |> Nx.slice([top, left], [rows, columns])
      |> then(&Nx.subtract(Nx.tensor(255, type: :s16), Nx.as_type(&1, :s16)))
      |> Nx.as_type(:u8)
      |> Nx.to_binary()

    {ink, rows, columns}
  end

  defp glyph_source(char) do
    if char =~ ~r/^\d$/ do
      label = String.to_integer(char)

      Enum.find(EmnistFixtures.glyphs(:digits), fn {glyph_label, _} -> glyph_label == label end)
      |> elem(1)
    else
      label = :binary.first(char) - ?A + 1

      Enum.find(EmnistFixtures.glyphs(:letters), fn {glyph_label, _} -> glyph_label == label end)
      |> elem(1)
    end
  end

  defp draw_dot(page, x, baseline) do
    paste(
      page,
      Nx.to_binary(Nx.broadcast(Nx.tensor(0, type: :u8), {@dot_size, @dot_size})),
      @dot_size,
      @dot_size,
      x,
      baseline - @dot_size
    )
  end

  defp ink_bounds(image) do
    {_height, width} = Nx.shape(image)
    values = Nx.to_flat_list(image)

    coordinates =
      for {value, index} <- Enum.with_index(values),
          value > 0,
          do: {div(index, width), rem(index, width)}

    rows = Enum.map(coordinates, &elem(&1, 0))
    columns = Enum.map(coordinates, &elem(&1, 1))

    {Enum.min(rows), Enum.min(columns), Enum.max(rows) - Enum.min(rows) + 1,
     Enum.max(columns) - Enum.min(columns) + 1}
  end

  defp box_place(%{kind: :cash_paid_box} = rect), do: {rect.row, :cash, rect.box}
  defp box_place(rect), do: {rect.row, rect.box}

  defp border(page, rect, stroke \\ @stroke) do
    {x, y, w, h} = rect_px(rect)

    edges = [
      {x, y, w, stroke},
      {x, y + h - stroke, w, stroke},
      {x, y, stroke, h},
      {x + w - stroke, y, stroke, h}
    ]

    Enum.reduce(edges, page, fn {x, y, w, h}, page ->
      tile = if stroke == @stroke, do: @border, else: 0
      paste(page, :binary.copy(<<tile>>, w * h), w, h, x, y)
    end)
  end

  defp rect_px(rect) do
    {round(rect.x_mm / 297.0 * @width), round(rect.y_mm / 210.0 * @height),
     round(rect.width_mm / 297.0 * @width), round(rect.height_mm / 210.0 * @height)}
  end

  defp paste(rows, _tile, _tile_width, tile_height, _x, _y) when tile_height <= 0, do: rows

  defp paste(rows, tile, tile_width, tile_height, x, y) do
    x = max(0, min(x, @width - 1))
    y = max(0, min(y, @height - 1))
    tile_width = min(tile_width, @width - x)
    tile_height = min(tile_height, @height - y)

    rows
    |> Enum.with_index()
    |> Enum.map(fn {row, index} ->
      if index in y..(y + tile_height - 1) do
        piece = binary_part(tile, (index - y) * tile_width, tile_width)

        binary_part(row, 0, x) <>
          piece <> binary_part(row, x + tile_width, @width - x - tile_width)
      else
        row
      end
    end)
  end

  defp grey_bytes(image) do
    tensor =
      image
      |> Image.to_nx!()
      |> then(fn tensor ->
        case Nx.shape(tensor) do
          {_, _, 4} ->
            tensor |> Nx.slice_along_axis(0, 3, axis: 2) |> Nx.mean(axes: [2]) |> Nx.round()

          {_, _, 3} ->
            tensor |> Nx.mean(axes: [2]) |> Nx.round()

          {_, _, 1} ->
            Nx.squeeze(tensor, axes: [2])

          {_, _} ->
            tensor
        end
      end)
      |> Nx.as_type(:u8)

    {height, width} = Nx.shape(tensor)
    {Nx.to_binary(tensor), height, width}
  end

  defp resize_nearest(image, source_height, source_width, height, width) do
    for row <- 0..(height - 1), into: <<>> do
      source_row = div(row * source_height, height)

      for column <- 0..(width - 1), into: <<>> do
        source_column = div(column * source_width, width)
        binary_part(image, source_row * source_width + source_column, 1)
      end
    end
  end

  # The page turns about its own centre into the same canvas, so the markers
  # keep their size and their crisp cell edges. Padding the canvas and scaling
  # it back into the PDF page shrank each 19 px marker cell to about 16 px,
  # and the blur cost the detector every marker at even the smallest angle.
  #
  # At the angles a scan is out by, the printed content stays inside the page:
  # the outer markers sit 7 mm from the edge, so two degrees swings them only
  # a few millimetres. The white border fills the rest.
  defp skew(rows, degrees) when degrees == 0, do: {Enum.join(rows), @height, @width}

  defp skew(rows, degrees) do
    source =
      rows
      |> Enum.join()
      |> Nx.from_binary(:u8)
      |> Nx.reshape({@height, @width})
      |> Evision.Mat.from_nx()

    rotation = Evision.getRotationMatrix2D({@width / 2, @height / 2}, degrees, 1.0)

    rotated =
      Evision.warpAffine(source, rotation, {@width, @height},
        flags: Evision.Constant.cv_INTER_NEAREST(),
        borderMode: Evision.Constant.cv_BORDER_CONSTANT(),
        borderValue: 255
      )

    {rotated |> Evision.Mat.to_nx() |> Nx.to_binary(), @height, @width}
  end

  # A minimal one-page PDF with the page as a FlateDecode DeviceGray image.
  defp pdf({image, height, width}) do
    page_width = 297.0 / 25.4 * 72
    page_height = 210.0 / 25.4 * 72
    content = "q #{page_width} 0 0 #{page_height} 0 0 cm /Im0 Do Q"
    compressed = :zlib.compress(image)

    objects = [
      "<</Type /Catalog /Pages 2 0 R>>",
      "<</Type /Pages /Kids [3 0 R] /Count 1>>",
      "<</Type /Page /Parent 2 0 R /MediaBox [0 0 #{page_width} #{page_height}] /Resources <</XObject <</Im0 4 0 R>>>> /Contents 5 0 R>>",
      "<</Type /XObject /Subtype /Image /Width #{width} /Height #{height} /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode /Length #{byte_size(compressed)}>>\nstream\n" <>
        compressed <> "\nendstream",
      "<</Length #{byte_size(content)}>>\nstream\n" <> content <> "\nendstream"
    ]

    {body, offsets} =
      objects
      |> Enum.with_index(1)
      |> Enum.reduce({"%PDF-1.4\n", []}, fn {object, number}, {body, offsets} ->
        {body <> "#{number} 0 obj\n" <> object <> "\nendobj\n", offsets ++ [byte_size(body)]}
      end)

    xref =
      Enum.map_join(Enum.with_index(offsets), "", fn {offset, _index} ->
        "#{String.pad_leading(Integer.to_string(offset), 10, "0")} 00000 n \n"
      end)

    body <>
      "xref\n0 #{length(objects) + 1}\n0000000000 65535 f \n" <>
      xref <>
      "trailer\n<</Size #{length(objects) + 1} /Root 1 0 R>>\nstartxref\n#{byte_size(body)}\n%%EOF\n"
  end
end
