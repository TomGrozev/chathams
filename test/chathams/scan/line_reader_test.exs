defmodule Chathams.Scan.LineReaderTest do
  use ExUnit.Case, async: true

  alias Chathams.Scan.LineReader

  @fixtures Path.expand("../../fixtures/line_reader", __DIR__)

  test "reads an amount crop restricted to digits and a decimal point" do
    result = LineReader.read(fixture("amount.png"), :amount)

    assert result.text == "9.0"
    assert result.agrees?
    assert result.score > 0.9
  end

  test "reads a sid character crop restricted to digits and capitals" do
    result = LineReader.read(fixture("sid.png"), :sid_char)

    assert result.text == "2"
    assert result.agrees?
    assert result.score > 0.9
  end

  test "reads a blank crop as empty with no score" do
    result = LineReader.read(fixture("blank.png"), :amount)

    assert result.text == ""
    assert result.score == nil
    assert result.agrees?
  end

  test "an interior space in the unrestricted read disagrees with the restricted read" do
    result = LineReader.read(fixture("amount.png") |> widen_gaps(80), :amount)

    assert result.text == "90"
    refute result.agrees?
  end

  test "concurrent reads of different crops keep their own results" do
    crops = [{"amount.png", :amount, "9.0"}, {"sid.png", :sid_char, "2"}]

    tasks =
      for {name, kind, expected} <- crops, _ <- 1..4 do
        Task.async(fn ->
          png = fixture(name)

          for _ <- 1..3 do
            {expected, LineReader.read(png, kind)}
          end
        end)
      end

    for task <- tasks,
        {expected, result} <- Task.await(task, 120_000) do
      assert result.text == expected
      assert result.agrees?
      assert is_float(result.score)
      assert result.score > 0.9
    end
  end

  defp widen_gaps(png, extra_px) do
    mat = Evision.imdecode(png, Evision.Constant.cv_IMREAD_GRAYSCALE())
    {height, width} = Evision.Mat.shape(mat)
    pixels = Evision.Mat.to_binary(mat)
    boundaries = column_boundaries(pixels, width, height)
    gap = :binary.copy(<<255>>, extra_px)

    widened =
      for y <- 0..(height - 1), into: <<>> do
        row = binary_part(pixels, y * width, width)

        {body, start} =
          Enum.reduce(boundaries, {<<>>, 0}, fn boundary, {acc, start} ->
            {acc <> binary_part(row, start, boundary - start) <> gap, boundary}
          end)

        body <> binary_part(row, start, width - start)
      end

    shape = {height, width + extra_px * length(boundaries)}
    Evision.imencode(".png", Evision.Mat.from_binary_by_shape(widened, :u8, shape))
  end

  # Column positions just after each run of ink columns, excluding the last run.
  defp column_boundaries(pixels, width, height) do
    columns =
      for x <- 0..(width - 1) do
        Enum.any?(0..(height - 1), fn y -> :binary.at(pixels, y * width + x) < 128 end)
      end

    {boundaries, _} =
      columns
      |> Enum.with_index()
      |> Enum.reduce({[], nil}, fn {ink?, x}, {acc, start} ->
        cond do
          ink? and start == nil -> {acc, x}
          not ink? and start != nil -> {[x | acc], nil}
          true -> {acc, start}
        end
      end)

    boundaries |> Enum.reverse() |> Enum.drop(-1)
  end

  defp fixture(name), do: @fixtures |> Path.join(name) |> File.read!()
end
