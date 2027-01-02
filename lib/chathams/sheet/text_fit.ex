defmodule Chathams.Sheet.TextFit do
  @moduledoc """
  Picks the largest font size at which a text fits its slot on the printed sheet.

  A slot cannot grow, because that would move the boxes the scan reader cuts.
  Text with many wide letters, and text saved under an older limit, therefore
  prints smaller instead of losing its end. The widths come from the font files
  the sheet prints with.
  """

  alias Chathams.Sheet.FontFile

  @type run :: {:regular | :bold, String.t()}

  @fonts Path.expand("../../../priv/static/fonts", __DIR__)
  @font_files %{
    regular: {"AtkinsonHyperlegible-Regular.ttf", "Inter-Regular.ttf"},
    bold: {"AtkinsonHyperlegible-Bold.ttf", "Inter-Bold.ttf"}
  }

  for {_weight, {text, digits}} <- @font_files, file <- [text, digits] do
    @external_resource Path.join(@fonts, file)
  end

  # The same choice as the sheet's font stack: digits from Inter, other letters
  # from Atkinson Hyperlegible, and Inter for the letters that one lacks.
  @advances Map.new(@font_files, fn {weight, {text, digits}} ->
              inter = @fonts |> Path.join(digits) |> File.read!() |> FontFile.advances()
              atkinson = @fonts |> Path.join(text) |> File.read!() |> FontFile.advances()

              {weight,
               inter |> Map.merge(atkinson) |> Map.merge(Map.take(inter, Enum.to_list(?0..?9)))}
            end)

  # A letter in neither font prints from a font on the admin's computer.
  @unknown_advance 1.4

  # Kerning and pixel rounding can make a printed line slightly wider than the
  # sum of its letters.
  @usable_width 0.98

  @step_pt 0.5
  @smallest_pt 1.0
  @mm_per_pt 25.4 / 72

  @doc """
  The font size in points for the text runs of one slot.

  `:points` is the full size, used whenever the text fits. `:line_height` is the
  line height as a multiple of the font size. Runs are separated by a space.
  """
  @spec font_size([run()], Chathams.Sheet.Template.rect(), keyword()) :: float()
  def font_size(runs, rect, opts) do
    points = Keyword.fetch!(opts, :points)
    line_height = Keyword.fetch!(opts, :line_height)
    pieces = Enum.flat_map(runs, &pieces/1)

    points
    |> Stream.iterate(&(&1 - @step_pt))
    |> Stream.take_while(&(&1 >= @smallest_pt))
    |> Enum.find(@smallest_pt, fn size ->
      size_mm = size * @mm_per_pt
      line_width = rect.width_mm * @usable_width / size_mm

      line_count(pieces, line_width) <= floor(rect.height_mm / (size_mm * line_height))
    end)
  end

  # A line can break at a space, and after a hyphen or a slash unless a digit follows.
  defp pieces({weight, text}) do
    for word <- text |> String.normalize(:nfc) |> String.split(),
        {part, index} <- word |> String.split(~r/(?<=[-\/])(?![-\/\d])/) |> Enum.with_index() do
      advances = for <<char::utf8 <- part>>, do: advance(weight, char)
      gap = if index == 0, do: advance(weight, ?\s), else: 0.0
      {gap, Enum.sum(advances), advances}
    end
  end

  defp advance(weight, char) do
    @advances |> Map.fetch!(weight) |> Map.get(char, @unknown_advance)
  end

  defp line_count(pieces, line_width) do
    {lines, _used} = Enum.reduce(pieces, {1, 0.0}, &place(&1, &2, line_width))
    lines
  end

  defp place({gap, width, _advances}, {lines, used}, line_width)
       when used > 0 and used + gap + width <= line_width do
    {lines, used + gap + width}
  end

  defp place({_gap, width, _advances}, {lines, used}, line_width) when width <= line_width do
    {start_line(lines, used), width}
  end

  # A piece longer than a whole line breaks between letters.
  defp place({_gap, _width, advances}, {lines, used}, line_width) do
    Enum.reduce(advances, {start_line(lines, used), 0.0}, fn
      advance, {lines, used} when used + advance <= line_width -> {lines, used + advance}
      advance, {lines, _used} -> {lines + 1, advance}
    end)
  end

  defp start_line(lines, used) when used > 0, do: lines + 1
  defp start_line(lines, _used), do: lines
end
