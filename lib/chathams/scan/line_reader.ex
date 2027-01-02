defmodule Chathams.Scan.LineReader do
  @moduledoc """
  Reads one amount box or sid cell crop with PP-OCRv5 English recognition,
  run through Evision's OpenCV DNN.

  The crop is decoded as greyscale, resized the way the model was trained to
  see it (Pillow's bilinear resize, height 48, width at most 320, zero padded
  on the right), normalised to `[-1, 1]` and passed through the fixed
  `1 x 3 x 48 x 320` ONNX model once. Two greedy CTC decodes share that one
  forward pass: one restricted to the characters the kind of crop can hold
  and one unrestricted, so `agrees?` says whether the restriction changed
  anything.

  The model is `en_PP-OCRv5_mobile_rec` from PaddleOCR and is Apache-2.0
  licensed; see `priv/ppocr/NOTICE`.

  OpenCV's `Net` is mutable: `setInput` then `forward` cannot be shared by
  concurrent callers. The model bytes and character table are loaded once
  into `:persistent_term`; each calling process keeps
  one Net built from those bytes in its process dictionary and reuses it for
  every crop it reads. A scan's Oban read worker is one caller for the whole
  scan, and separate scans read concurrently without sharing a Net.
  """

  alias Chathams.Scan.LineResize
  alias Evision.DNN.Net
  alias Evision.Mat

  @img_height 48
  @max_width 320
  @steps 40
  @classes 438
  @row_bytes @classes * 4
  @blank 0
  @min_probability 1.0e-12

  @amount_chars "0123456789."
  @sid_chars "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"

  @type kind :: :amount | :sid_char

  @typedoc """
  One crop reading: the restricted text, the lowest score of its emitted
  characters (`nil` when nothing was emitted), and whether the unrestricted
  decode gives the same text.
  """
  @type result :: %{text: String.t(), score: float() | nil, agrees?: boolean()}

  @doc """
  Reads one greyscale PNG crop as an amount (`:amount`) or one sid cell
  character (`:sid_char`).

  Amount text keeps only digits and `.`; a sid cell keeps only digits and
  capital letters. `score` is the least confident emitted character's
  probability after the restriction, or `nil` for a blank crop.
  """
  @spec read(png :: binary(), kind()) :: result()
  def read(png, kind) when is_binary(png) and kind in [:amount, :sid_char] do
    model = model()
    net = net(model)
    {gray, in_h, in_w} = grayscale(png)
    resized_width = min(@max_width, ceil(@img_height * in_w / in_h))

    resized =
      LineResize.resize(gray, in_h: in_h, in_w: in_w, out_h: @img_height, out_w: resized_width)

    probs = probs(net, blob(resized, resized_width))
    {text, score} = decode(model, probs, Map.fetch!(model.keeps, kind))
    {unrestricted, _score} = decode(model, probs, nil)

    %{text: text, score: score, agrees?: text == unrestricted}
  end

  defp grayscale(png) do
    image = Evision.imdecode(png, Evision.Constant.cv_IMREAD_GRAYSCALE())
    {in_h, in_w} = Mat.shape(image)
    {Mat.to_binary(image), in_h, in_w}
  end

  # The model's input is NCHW float32: the normalised greyscale plane repeated
  # for three channels, right padded with zero to 320 columns.
  defp blob(resized, width) do
    pad = :binary.copy(<<0.0::float-little-32>>, @max_width - width)

    plane =
      for y <- 0..(@img_height - 1), into: <<>> do
        row = binary_part(resized, y * width, width)

        pixels =
          for <<pixel <- row>>, into: <<>> do
            <<normalise(pixel)::float-little-32>>
          end

        pixels <> pad
      end

    :binary.copy(plane, 3)
  end

  defp normalise(pixel) do
    divided = f32(pixel / 255.0)
    centred = f32(divided - 0.5)
    f32(centred / 0.5)
  end

  # Matches Nx's float32 arithmetic, which rounds after every operation.
  defp f32(value) do
    <<rounded::float-little-32>> = <<value::float-little-32>>
    rounded
  end

  defp probs(net, blob) do
    input = Mat.from_binary_by_shape(blob, :f32, {1, 3, @img_height, @max_width})

    # setInput returns the Net or an error; matching the Net raises on error
    # instead of forwarding the input left by the previous crop.
    %Net{} = Net.setInput(net, input)

    # The returned Mat aliases the net's output buffer, which the next forward
    # overwrites; to_binary copies it out. The input Mat must stay referenced
    # until forward has returned because setInput keeps a shallow view of it.
    output = Net.forward(net) |> List.wrap() |> hd()
    binary = Mat.to_binary(output)
    _ = Mat.shape(input)
    binary
  end

  defp decode(model, probs, keep) do
    {chars, scores, _prev} =
      Enum.reduce(0..(@steps - 1), {[], [], -1}, fn step, state ->
        row = binary_part(probs, step * @row_bytes, @row_bytes)
        {k, score} = step(row, keep)
        emit(model, k, score, state)
      end)

    # Trim only the ends: an interior space from the unrestricted decode must
    # keep the two reads different.
    text =
      chars
      |> Enum.reverse()
      |> IO.iodata_to_binary()
      |> String.trim()

    score = if scores == [], do: nil, else: Enum.min(scores)
    {text, score}
  end

  defp emit(_model, k, _score, {chars, scores, _prev}) when k == @blank,
    do: {chars, scores, @blank}

  defp emit(_model, k, _score, {chars, scores, prev}) when k == prev,
    do: {chars, scores, k}

  defp emit(model, k, score, {chars, scores, _prev}) do
    case char(model, k) do
      "" -> {chars, scores, k}
      ch -> {[ch | chars], [score | scores], k}
    end
  end

  defp char(%{chars: chars}, k) do
    size = tuple_size(chars)

    cond do
      k >= 1 and k <= size -> elem(chars, k - 1)
      k == size + 1 -> " "
      true -> ""
    end
  end

  defp step(row, nil), do: argmax(row)

  defp step(row, keep) do
    pairs =
      Enum.map(keep, fn idx ->
        {idx, log_probability(read_f32(row, idx))}
      end)

    {max_k, max_log} = Enum.max_by(pairs, fn {idx, log} -> {log, -idx} end)

    total =
      Enum.reduce(pairs, 0.0, fn {_idx, log}, acc ->
        f32(acc + f32(:math.exp(f32(log - max_log))))
      end)

    {max_k, f32(1.0 / total)}
  end

  defp argmax(row), do: argmax(row, 0, 0, -1.0)

  defp argmax(<<>>, _idx, best_k, best), do: {best_k, best}

  defp argmax(<<value::float-little-32, rest::binary>>, idx, best_k, best) do
    if value > best do
      argmax(rest, idx + 1, idx, value)
    else
      argmax(rest, idx + 1, best_k, best)
    end
  end

  defp log_probability(probability) do
    clipped =
      cond do
        probability < @min_probability -> f32(@min_probability)
        probability > 1.0 -> 1.0
        true -> probability
      end

    f32(:math.log(clipped))
  end

  defp read_f32(row, idx) do
    <<value::float-little-32>> = binary_part(row, idx * 4, 4)
    value
  end

  defp model do
    key = {__MODULE__, :model}

    case :persistent_term.get(key, nil) do
      nil ->
        model = load_model()
        :persistent_term.put(key, model)
        model

      model ->
        model
    end
  end

  defp load_model do
    dir = Path.join(:code.priv_dir(:chathams), "ppocr")
    <<"\n", rest::binary>> = File.read!(Path.join(dir, "ppocr_dict.txt"))
    chars = rest |> String.split("\n") |> Enum.drop(-1) |> List.to_tuple()
    index = chars |> Tuple.to_list() |> Enum.with_index(1) |> Map.new()

    %{
      onnx: File.read!(Path.join(dir, "fixed_opt.onnx")),
      chars: chars,
      keeps: %{
        amount: keep_indices(index, @amount_chars),
        sid_char: keep_indices(index, @sid_chars)
      }
    }
  end

  defp keep_indices(index, allowed) do
    allowed
    |> String.graphemes()
    |> Enum.map(&Map.fetch!(index, &1))
    |> then(&Enum.sort([@blank | &1]))
  end

  defp net(model) do
    key = {__MODULE__, :net}

    case Process.get(key) do
      nil ->
        net = build_net(model)
        Process.put(key, net)
        net

      net ->
        net
    end
  end

  defp build_net(%{onnx: onnx}) do
    case Evision.DNN.readNetFromONNXBuffer(onnx) do
      %Evision.DNN.Net{} = net -> net
      {:error, reason} -> raise "PP-OCR model failed to load: #{inspect(reason)}"
    end
  end
end
