defmodule Chathams.Scan.Ink do
  @moduledoc """
  Turns one box or cell crop into the ink components the CNN may read.

  The crop is thresholded with Otsu. 8-connected components under 8 px and
  components that touch the crop edge are dropped. A box with no component
  left is empty. A component no higher and no wider than 0.35 of the tallest
  glyph, with an area under 70 px, is marked as the decimal point.

  Each component is returned as white ink on a black background, cropped to
  its own bounding box, because that is what `Chathams.Scan.Cnn.preprocess/1`
  expects.

  Deliberately does not recognise characters, choose cuts or score anything.
  It reports ink, not meaning.
  """

  @typedoc """
  One connected ink component, in pixels of the crop, with its ink image.
  """
  @type component :: %{
          image: Nx.Tensor.t(),
          x_px: non_neg_integer(),
          y_px: non_neg_integer(),
          width_px: pos_integer(),
          height_px: pos_integer(),
          area_px: pos_integer(),
          decimal_point?: boolean()
        }

  @type t :: %__MODULE__{
          empty?: boolean(),
          components: [component()]
        }

  defstruct empty?: true, components: []

  @doc """
  Reads the ink of one crop, an 8-bit greyscale image.

  Returns the components in x order. `empty?: true` means the component rules
  left nothing; it is not an error and the reader then gives the box no amount.
  """
  @spec read(crop :: binary()) :: t()
  def read(crop) when is_binary(crop) do
    pixels = crop_pixels(crop)
    {_height, width} = Nx.shape(pixels)
    values = Nx.to_flat_list(pixels)

    case otsu(values) do
      nil ->
        %__MODULE__{}

      threshold ->
        mask = values |> Enum.map(&(&1 <= threshold)) |> List.to_tuple()

        components =
          mask
          |> components(width)
          |> Enum.map(&measure(&1, mask, width))
          |> Enum.reject(&(&1.area_px < 8 or &1.touches_edge?))
          |> mark_decimal_points()
          |> Enum.sort_by(&{&1.x_px, &1.y_px})
          |> Enum.map(&Map.delete(&1, :touches_edge?))

        %__MODULE__{empty?: components == [], components: components}
    end
  end

  # The tallest component of the read is the glyph height the decimal rule
  # compares against.
  defp mark_decimal_points(components) do
    tallest = components |> Enum.map(& &1.height_px) |> Enum.max(fn -> 0 end)
    Enum.map(components, &Map.put(&1, :decimal_point?, decimal?(&1, tallest)))
  end

  defp crop_pixels(crop) do
    crop
    |> Image.open!()
    |> Image.to_nx!()
    |> then(fn tensor ->
      if Nx.rank(tensor) == 3, do: Nx.squeeze(tensor, axes: [2]), else: tensor
    end)
  end

  # Otsu's threshold over the 256-bin histogram, from prefix sums, so the cost
  # does not grow with the crop area. Returns nil when the crop holds a single
  # tone, which is a blank box.
  defp otsu(values) do
    counts =
      Enum.reduce(values, List.to_tuple(List.duplicate(0, 256)), fn value, counts ->
        put_elem(counts, value, elem(counts, value) + 1)
      end)

    total = length(values)

    {counts, sums} =
      counts
      |> Tuple.to_list()
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn {count, value}, {counts, sums} ->
        {[count | counts], [count * value | sums]}
      end)

    prefix_count = counts |> Enum.reverse() |> Enum.scan(&+/2) |> List.to_tuple()
    prefix_sum = sums |> Enum.reverse() |> Enum.scan(&+/2) |> List.to_tuple()

    {best_threshold, _best_variance} =
      Enum.reduce(0..254, {nil, -1.0}, fn threshold, best ->
        otsu_step(threshold, best, prefix_count, prefix_sum, total)
      end)

    best_threshold
  end

  # A threshold with an empty side cannot split the histogram, so the best
  # threshold so far stands.
  defp otsu_step(threshold, {best, best_variance}, prefix_count, prefix_sum, total) do
    background = elem(prefix_count, threshold)
    foreground = total - background

    if background == 0 or foreground == 0 do
      {best, best_variance}
    else
      variance = between_group_variance(threshold, background, foreground, prefix_sum)

      if variance > best_variance, do: {threshold, variance}, else: {best, best_variance}
    end
  end

  defp between_group_variance(threshold, background, foreground, prefix_sum) do
    sum_background = elem(prefix_sum, threshold)
    mean_background = sum_background / background
    mean_foreground = (elem(prefix_sum, 255) - sum_background) / foreground
    background * foreground * (mean_background - mean_foreground) ** 2
  end

  defp components(mask, width) do
    size = tuple_size(mask)

    Enum.reduce(0..(size - 1), {MapSet.new(), []}, fn index, {seen, result} ->
      cond do
        not elem(mask, index) ->
          {seen, result}

        MapSet.member?(seen, index) ->
          {seen, result}

        true ->
          {component, seen} = flood(index, mask, seen, width)
          {seen, [component | result]}
      end
    end)
    |> elem(1)
  end

  defp flood(start, mask, seen, width) do
    height = div(tuple_size(mask), width)
    do_flood(:queue.from_list([start]), mask, MapSet.put(seen, start), width, height, [])
  end

  defp do_flood(queue, mask, seen, width, height, acc) do
    case :queue.out(queue) do
      {:empty, _} ->
        {acc, seen}

      {{:value, index}, rest} ->
        r = div(index, width)
        c = rem(index, width)
        neighbours = neighbours(r, c, width, height)
        {rest, seen} = enqueue_neighbours(neighbours, rest, seen, mask)
        do_flood(rest, mask, seen, width, height, [index | acc])
    end
  end

  # The 8 neighbours of a pixel, as flat mask indexes, inside the crop.
  defp neighbours(r, c, width, height) do
    for dr <- -1..1, dc <- -1..1, {dr, dc} != {0, 0}, reduce: [] do
      acc ->
        nr = r + dr
        nc = c + dc

        if nr in 0..(height - 1) and nc in 0..(width - 1) do
          [nr * width + nc | acc]
        else
          acc
        end
    end
  end

  defp enqueue_neighbours(neighbours, queue, seen, mask) do
    Enum.reduce(neighbours, {queue, seen}, fn neighbour, {queue, seen} ->
      if elem(mask, neighbour) and not MapSet.member?(seen, neighbour) do
        {:queue.in(neighbour, queue), MapSet.put(seen, neighbour)}
      else
        {queue, seen}
      end
    end)
  end

  defp measure(pixels, mask, width) do
    {rows, columns} =
      pixels |> Enum.map(fn index -> {div(index, width), rem(index, width)} end) |> Enum.unzip()

    {top, bottom} = {Enum.min(rows), Enum.max(rows)}
    {left, right} = {Enum.min(columns), Enum.max(columns)}
    height = bottom - top + 1
    image_width = right - left + 1
    membership = MapSet.new(pixels)

    flat =
      for r <- top..bottom, c <- left..right do
        if MapSet.member?(membership, r * width + c), do: 255, else: 0
      end

    %{
      image:
        flat |> :binary.list_to_bin() |> Nx.from_binary(:u8) |> Nx.reshape({height, image_width}),
      x_px: left,
      y_px: top,
      width_px: image_width,
      height_px: height,
      area_px: length(pixels),
      decimal_point?: false,
      touches_edge?: touches_edge?(rows, columns, mask, width)
    }
  end

  defp touches_edge?(rows, columns, mask, width) do
    height = div(tuple_size(mask), width)

    Enum.min(rows) == 0 or Enum.max(rows) == height - 1 or Enum.min(columns) == 0 or
      Enum.max(columns) == width - 1
  end

  defp decimal?(component, tallest) do
    tallest > 0 and component.height_px <= 0.35 * tallest and
      component.width_px <= 0.35 * tallest and component.area_px < 70
  end
end
