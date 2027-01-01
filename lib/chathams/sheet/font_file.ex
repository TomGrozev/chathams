defmodule Chathams.Sheet.FontFile do
  @moduledoc false

  @doc false
  @spec advances(binary()) :: %{char() => float()}
  def advances(font) do
    tables = tables(font)

    <<_::binary-size(18), units_per_em::16, _::binary>> = tables["head"]
    <<_::binary-size(34), metric_count::16, _::binary>> = tables["hhea"]
    metrics = binary_part(tables["hmtx"], 0, metric_count * 4)

    widths =
      List.to_tuple(for <<advance::16, _bearing::16 <- metrics>>, do: advance / units_per_em)

    # Glyphs past the last metric all share its width.
    Map.new(glyphs(tables["cmap"]), fn {char, glyph} ->
      {char, elem(widths, min(glyph, metric_count - 1))}
    end)
  end

  defp tables(<<_version::32, count::16, _search::48, rest::binary>> = font) do
    records = binary_part(rest, 0, count * 16)

    for <<tag::binary-size(4), _checksum::32, offset::32, length::32 <- records>>, into: %{} do
      {tag, binary_part(font, offset, length)}
    end
  end

  # Reads the Windows Unicode character map (platform 3, encoding 1, format 4).
  defp glyphs(<<_version::16, count::16, rest::binary>> = cmap) do
    records = binary_part(rest, 0, count * 8)
    [offset] = for <<3::16, 1::16, offset::32 <- records>>, do: offset

    <<4::16, _length::16, _language::16, size::16, _search::48, ends::binary-size(size), _pad::16,
      starts::binary-size(size), deltas::binary-size(size), ranges::binary>> =
      binary_part(cmap, offset, byte_size(cmap) - offset)

    for segment <- 0..(div(size, 2) - 1),
        char <- uint16(starts, segment * 2)..uint16(ends, segment * 2),
        char != 0xFFFF,
        glyph = glyph(char, segment, starts, deltas, ranges),
        glyph != 0 do
      {char, glyph}
    end
  end

  defp glyph(char, segment, starts, deltas, ranges) do
    delta = uint16(deltas, segment * 2)

    case uint16(ranges, segment * 2) do
      0 ->
        rem(char + delta, 0x10000)

      range_offset ->
        # The offset counts from its own position in the table.
        position = segment * 2 + range_offset + 2 * (char - uint16(starts, segment * 2))
        glyph = uint16(ranges, position)
        if glyph == 0, do: 0, else: rem(glyph + delta, 0x10000)
    end
  end

  defp uint16(binary, position) do
    binary |> binary_part(position, 2) |> :binary.decode_unsigned()
  end
end
