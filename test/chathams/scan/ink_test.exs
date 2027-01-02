defmodule Chathams.Scan.InkTest do
  use ExUnit.Case, async: true

  alias Chathams.Scan.Ink

  test "a thick pen dot between tall glyphs is a decimal point" do
    ink = Ink.read(dot_crop(10))

    dot = Enum.find(ink.components, &(&1.width_px == 10 and &1.height_px == 10))

    assert dot.decimal_point?
  end

  defp dot_crop(dot_px) do
    height = 120
    width = 200

    pixels =
      for y <- 0..(height - 1), x <- 0..(width - 1), into: <<>> do
        bar = y in 20..99 and (x in 20..29 or x in 160..169)

        dot =
          y in 85..(85 + dot_px - 1) and x in 90..(90 + dot_px - 1)

        <<if(bar or dot, do: 0, else: 255)>>
      end

    Evision.imencode(
      ".png",
      Evision.Mat.from_binary_by_shape(pixels, :u8, {height, width})
    )
  end
end
