defmodule Chathams.Scan.Cnn do
  @moduledoc """
  The per-character CNN that reads price boxes and cash paid boxes, and sid cells.

  One Axon definition serves both training (`mix chathams.cnn.train`) and
  inference. A head is either `:digits` (10 classes) or `:alphanumeric`
  (36 classes: digits then capital letters).

  A glyph is prepared for the network with `preprocess/1`: white ink, the
  longest side of the ink scaled to 20 px, centred in a 28 x 28 box. Callers
  batch every prepared glyph of a page into one `probabilities/2` call.
  """

  @side 28
  @glyph_side 20
  @digit_classes ~w(0 1 2 3 4 5 6 7 8 9)
  @letter_classes Enum.map(?A..?Z, &<<&1>>)

  @type head :: :digits | :alphanumeric

  @doc """
  The classes the head returns, in probability order.
  """
  @spec classes(head()) :: [String.t()]
  def classes(:digits), do: @digit_classes
  def classes(:alphanumeric), do: @digit_classes ++ @letter_classes

  @doc """
  The Axon definition used by both training and inference.
  """
  @spec model(head()) :: Axon.t()
  def model(head) do
    Axon.input("glyph", shape: {nil, @side, @side, 1})
    |> Axon.conv(32, kernel_size: 5, padding: :same, activation: :relu)
    |> Axon.max_pool(kernel_size: 2)
    |> Axon.conv(64, kernel_size: 5, padding: :same, activation: :relu)
    |> Axon.max_pool(kernel_size: 2)
    |> Axon.flatten()
    |> Axon.dense(128, activation: :relu)
    |> Axon.dropout(rate: 0.5)
    |> Axon.dense(length(classes(head)), activation: :softmax)
  end

  @doc """
  Prepares one white-ink glyph, of any size, for the network.

  The ink's bounding box is cut from the glyph, its longest side is scaled
  to 20 px, and it is centred in a 28 x 28 box. The result has shape
  `{28, 28, 1}` with values from 0.0 to 1.0. A glyph with no ink gives a
  blank box.
  """
  @spec preprocess(Nx.Tensor.t()) :: Nx.Tensor.t()
  def preprocess(glyph) do
    glyph = Nx.as_type(glyph, :f32)

    case ink_bounds(glyph) do
      nil ->
        Nx.broadcast(Nx.tensor(0.0), {@side, @side, 1})

      {top, left, height, width} ->
        glyph
        |> Nx.slice([top, left], [height, width])
        |> scale_to_glyph_side()
        |> centre()
        |> Nx.new_axis(-1)
        |> Nx.divide(255)
    end
  end

  @doc """
  Per-class probabilities for a batch of prepared glyphs, shape `{batch, 28, 28, 1}`.
  """
  @spec probabilities(head(), Nx.Tensor.t()) :: Nx.Tensor.t()
  def probabilities(head, %Nx.Tensor{shape: {_batch, @side, @side, 1}} = glyphs) do
    {predict, model_state} = serving(head)
    predict.(model_state, glyphs)
  end

  @doc """
  The committed weights for a head, in the app's private directory.
  """
  @spec weights_path(head()) :: Path.t()
  def weights_path(head) do
    Path.join([:code.priv_dir(:chathams), "cnn", "#{head}.params"])
  end

  # The model and its weights are loaded once per head and kept read-only.
  defp serving(head) do
    key = {__MODULE__, :serving, head}

    case :persistent_term.get(key, nil) do
      nil ->
        {_init, predict} = Axon.build(model(head), compiler: EXLA, mode: :inference)

        model_state =
          head |> weights_path() |> File.read!() |> Nx.deserialize() |> Axon.ModelState.new()

        :persistent_term.put(key, {predict, model_state})
        {predict, model_state}

      serving ->
        serving
    end
  end

  defp ink_bounds(glyph) do
    mask = Nx.greater(glyph, 0)
    rows = Nx.any(mask, axes: [1])
    columns = Nx.any(mask, axes: [0])

    if Nx.to_number(Nx.sum(rows)) == 0 do
      nil
    else
      {height, width} = Nx.shape(glyph)
      top = first_true(rows)
      bottom = height - 1 - first_true(Nx.reverse(rows))
      left = first_true(columns)
      right = width - 1 - first_true(Nx.reverse(columns))

      {top, left, bottom - top + 1, right - left + 1}
    end
  end

  defp first_true(flags) do
    flags |> Nx.as_type(:u8) |> Nx.argmax() |> Nx.to_number()
  end

  defp scale_to_glyph_side(image) do
    {height, width} = Nx.shape(image)
    longest = max(height, width)

    height = max(1, div(height * @glyph_side + div(longest, 2), longest))
    width = max(1, div(width * @glyph_side + div(longest, 2), longest))

    resize(image, height, width)
  end

  # Nearest-neighbour sampling at pixel centres.
  defp resize(image, target_height, target_width) do
    {height, width} = Nx.shape(image)

    image
    |> Nx.take(sample_indices(target_height, height), axis: 0)
    |> Nx.take(sample_indices(target_width, width), axis: 1)
  end

  defp sample_indices(target, source) do
    Nx.iota({target}, type: :s64)
    |> Nx.multiply(2 * source)
    |> Nx.add(source)
    |> Nx.divide(2 * target)
    |> Nx.floor()
    |> Nx.as_type(:s64)
  end

  defp centre(image) do
    {height, width} = Nx.shape(image)
    top = div(@side - height, 2)
    left = div(@side - width, 2)

    Nx.broadcast(Nx.tensor(0.0), {@side, @side})
    |> Nx.put_slice([top, left], image)
  end
end
