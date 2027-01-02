defmodule Chathams.Scan.LineResize do
  @moduledoc false
  # Pillow's bilinear resize of one-band 8-bit images, for preparing a crop
  # for PP-OCRv5. OpenCV's resize does not reproduce the pixels the model was
  # evaluated on. Pillow antialiases its triangle filter when downscaling
  # (support = 1 / scale), keeps 22-bit fixed-point coefficients with an 8-bit
  # intermediate between the two passes, and runs the horizontal pass first
  # unless the height shrinks more than twice as much as the width. Ported
  # from Pillow 13.0.0's src/libImaging/Resample.c.

  # Pillow's 22-bit fixed-point filter coefficients and rounding half-unit.
  @unit 4_194_304
  @half 2_097_152

  @doc false
  @spec resize(binary(), keyword()) :: binary()
  def resize(gray, opts) when is_binary(gray) and is_list(opts) do
    in_h = Keyword.fetch!(opts, :in_h)
    in_w = Keyword.fetch!(opts, :in_w)
    out_h = Keyword.fetch!(opts, :out_h)
    out_w = Keyword.fetch!(opts, :out_w)

    if byte_size(gray) == in_h * in_w and out_h > 0 and out_w > 0 do
      resample(gray, in_h, in_w, out_w, out_h)
    else
      raise ArgumentError, "gray size does not match in_h * in_w"
    end
  end

  defp resample(gray, in_h, in_w, out_w, out_h) do
    need_h? = out_w != in_w
    need_v? = out_h != in_h
    horizontal_first? = not (in_h - out_h > 0 and in_h - out_h > (in_w - out_w) * 2)

    cond do
      not need_h? and not need_v? ->
        gray

      horizontal_first? ->
        rows =
          if need_h?, do: horizontal(gray, in_h, in_w, coeffs(in_w, out_w)), else: gray

        if need_v?, do: vertical(rows, out_w, coeffs(in_h, out_h)), else: rows

      true ->
        rows = vertical(gray, in_w, coeffs(in_h, out_h))
        if need_h?, do: horizontal(rows, out_h, in_w, coeffs(in_w, out_w)), else: rows
    end
  end

  defp horizontal(rows, row_count, in_w, coeffs) do
    terms = horizontal_terms(coeffs)

    for y <- 0..(row_count - 1), into: <<>> do
      row = binary_part(rows, y * in_w, in_w)

      for term <- terms, into: <<>> do
        <<sample_row(row, term, @half)::8>>
      end
    end
  end

  defp horizontal_terms(coeffs) do
    for {start, weights} <- coeffs do
      weights
      |> Enum.with_index()
      |> Enum.map(fn {weight, offset} -> {start + offset, weight} end)
    end
  end

  defp sample_row(_row, [], acc), do: clip(acc)

  defp sample_row(row, [{x, weight} | rest], acc) do
    sample_row(row, rest, acc + weight * :binary.at(row, x))
  end

  defp vertical(rows, in_w, coeffs) do
    terms = vertical_terms(coeffs, in_w)

    for term <- terms, into: <<>> do
      for x <- 0..(in_w - 1), into: <<>> do
        <<sample_column(rows, x, term, @half)::8>>
      end
    end
  end

  defp vertical_terms(coeffs, width) do
    for {start, weights} <- coeffs do
      weights
      |> Enum.with_index()
      |> Enum.map(fn {weight, offset} -> {(start + offset) * width, weight} end)
    end
  end

  defp sample_column(_rows, _x, [], acc), do: clip(acc)

  defp sample_column(rows, x, [{offset, weight} | rest], acc) do
    sample_column(rows, x, rest, acc + weight * :binary.at(rows, offset + x))
  end

  defp coeffs(in_size, out_size) do
    scale = in_size / out_size
    filter_scale = max(scale, 1.0)
    inv = 1.0 / filter_scale

    for xx <- 0..(out_size - 1) do
      center = (xx + 0.5) * scale
      xmin = max(trunc(center - filter_scale + 0.5), 0)
      xmax = min(trunc(center + filter_scale + 0.5), in_size)

      raw = raw_weights(xmin, xmax, center, inv)
      {xmin, normalise_weights(raw)}
    end
  end

  defp raw_weights(xmin, xmax, center, inv) do
    if xmax > xmin do
      for x <- xmin..(xmax - 1), do: bilinear((x - center + 0.5) * inv)
    else
      []
    end
  end

  defp normalise_weights(raw) do
    total = Enum.sum(raw)
    Enum.map(raw, &fixed_weight(&1, total))
  end

  defp fixed_weight(_w, total) when total == 0.0, do: 0
  defp fixed_weight(w, total), do: fixed(w / total)

  defp bilinear(arg) do
    distance = abs(arg)
    if distance < 1.0, do: 1.0 - distance, else: 0.0
  end

  defp fixed(w) when w >= 0.0, do: trunc(0.5 + w * @unit)
  defp fixed(w), do: trunc(-0.5 + w * @unit)

  defp clip(acc), do: acc |> div(@unit) |> max(0) |> min(255)
end
