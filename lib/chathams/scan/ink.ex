defmodule Chathams.Scan.Ink do
  @moduledoc """
  Turns one box or cell crop into the ink components the reader uses.

  The crop is thresholded with Otsu. 8-connected components under 8 px are
  dropped. A component that touches the crop edge and lies wholly within the
  border band is a printed border or a neighbour's stroke and is dropped. A
  component that reaches past the border band is dropped and marks the read
  `clipped?: true` when it spans at least 0.9 of the crop in one direction
  and is at most 0.1 of the crop thick in the other, spans at least 0.9 of
  the crop in both directions, or is no thicker on average than a printed
  border stroke; the dropped ink holds a glyph joined to the border. Any other
  edge component is a handwriting component clipped by the crop edge and is
  kept with `clipped?: true`. A box with no component left is empty. A
  component no higher and no wider than 0.35 of the tallest glyph, with an
  area under 70 px and not clipped, is marked as the decimal point.

  Each component is returned as white ink on a black background, cropped to
  its own bounding box.

  Deliberately does not recognise characters, choose cuts or score anything.
  It reports ink, not meaning.
  """

  # The printed border is a few pixels thick at 300 dpi. An edge component no
  # thicker on average than this is a border fragment; ink beyond the border
  # band of the crop is a glyph joined to the border.
  @stroke_thickness_px 2.5
  @border_band_fraction 0.04
  @interior_px 8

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
          decimal_point?: boolean(),
          clipped?: boolean()
        }

  @type t :: %__MODULE__{
          empty?: boolean(),
          components: [component()],
          clipped?: boolean()
        }

  defstruct empty?: true, components: [], clipped?: false

  @doc """
  Reads the ink of one crop, an 8-bit greyscale image.

  Returns the components in x order. `empty?: true` means the component rules
  left nothing; it is not an error and the reader then gives the box no amount.
  """
  @spec read(crop :: binary()) :: t()
  def read(crop) when is_binary(crop) do
    mat = Evision.imdecode(crop, Evision.Constant.cv_IMREAD_GRAYSCALE())

    case Evision.minMaxLoc(mat) do
      {tone, tone, _min_loc, _max_loc} -> %__MODULE__{}
      _two_tones -> read_thresholded(mat)
    end
  end

  # A single-tone crop is a blank box: there is no threshold that splits it.
  defp read_thresholded(mat) do
    {crop_height, width} = Evision.Mat.shape(mat)

    {_threshold, binary} =
      Evision.threshold(
        mat,
        0,
        255,
        Evision.Constant.cv_THRESH_BINARY_INV() + Evision.Constant.cv_THRESH_OTSU()
      )

    {_count, labels, stats, _centroids} =
      Evision.connectedComponentsWithStats(binary, connectivity: 8)

    interior = interior_roi(labels, width, crop_height)

    {components, dropped_clipped?} =
      stats
      |> Evision.Mat.to_binary()
      |> stats_components(width, crop_height, interior)
      |> Enum.reduce({[], false}, fn {label, component}, {kept, clipped?} ->
        case keep(component, width, crop_height) do
          {:keep, component} -> {[{label, component} | kept], clipped?}
          {:drop, true} -> {kept, true}
          {:drop, false} -> {kept, clipped?}
        end
      end)

    components =
      Enum.map(components, fn {label, component} ->
        Map.put(component, :image, component_image(labels, label, component))
      end)

    clipped? = dropped_clipped? or Enum.any?(components, & &1.clipped?)

    components =
      components
      |> mark_decimal_points()
      |> Enum.sort_by(&{&1.x_px, &1.y_px})
      |> Enum.map(&Map.drop(&1, [:touches_edge?, :interior_px]))

    %__MODULE__{empty?: components == [], components: components, clipped?: clipped?}
  end

  # A component under 8 px is noise. An edge component is kept only when it is
  # handwriting, not a border line or a neighbour's stroke; the kept edge
  # component is marked clipped so the reader sends the box to review. A
  # dropped edge component that reaches past the border band carries a glyph
  # joined to the border, so it still marks the read clipped.
  defp keep(%{area_px: area_px}, _width, _height) when area_px < 8, do: {:drop, false}

  defp keep(%{touches_edge?: false} = component, _width, _height) do
    {:keep, Map.put(component, :clipped?, false)}
  end

  defp keep(%{touches_edge?: true} = component, width, height) do
    cond do
      component.interior_px < @interior_px ->
        {:drop, false}

      edge_line?(component, width, height) ->
        {:drop, true}

      true ->
        {:keep, Map.put(component, :clipped?, true)}
    end
  end

  # A printed border or a neighbour's stroke spans nearly the whole crop in
  # one direction, thin or framing the whole crop, or is no thicker than the
  # printed border stroke (a segmented or broken border line); a clipped glyph
  # is thicker than that.
  defp edge_line?(component, width, height) do
    wide? = component.width_px >= 0.9 * width
    tall? = component.height_px >= 0.9 * height
    thin? = component.width_px <= 0.1 * width or component.height_px <= 0.1 * height

    stroke? =
      component.area_px <= @stroke_thickness_px * max(component.width_px, component.height_px)

    (wide? and tall?) or ((wide? or tall?) and thin?) or stroke?
  end

  # The tallest component of the read is the glyph height the decimal rule
  # compares against.
  defp mark_decimal_points(components) do
    tallest = components |> Enum.map(& &1.height_px) |> Enum.max(fn -> 0 end)
    Enum.map(components, &Map.put(&1, :decimal_point?, decimal?(&1, tallest)))
  end

  # OpenCV labels the ink components in raster order and reports each bounding
  # box and area in stats; label 0 is the background.
  defp stats_components(stats, width, height, interior) do
    <<_left::little-signed-32, _top::little-signed-32, _component_width::little-signed-32,
      _component_height::little-signed-32, _area::little-signed-32, rest::binary>> = stats

    decode_stats(rest, 1, {width, height}, interior, [])
  end

  defp decode_stats(<<>>, _label, _size, _interior, acc), do: Enum.reverse(acc)

  defp decode_stats(
         <<left::little-signed-32, top::little-signed-32, component_width::little-signed-32,
           component_height::little-signed-32, area::little-signed-32, rest::binary>>,
         label,
         {width, height},
         interior,
         acc
       ) do
    touches_edge? =
      left == 0 or top == 0 or left + component_width == width or
        top + component_height == height

    component = %{
      image: nil,
      x_px: left,
      y_px: top,
      width_px: component_width,
      height_px: component_height,
      area_px: area,
      decimal_point?: false,
      touches_edge?: touches_edge?,
      interior_px: interior_px(touches_edge?, label, area, interior)
    }

    decode_stats(rest, label + 1, {width, height}, interior, [{label, component} | acc])
  end

  # The interior is the part of the crop past the border band, where a printed
  # border or a neighbour's stroke cannot reach.
  defp interior_roi(labels, width, height) do
    band = max(2, round(@border_band_fraction * min(width, height)))
    inner_width = width - 2 * (band + 1)
    inner_height = height - 2 * (band + 1)

    if inner_width > 0 and inner_height > 0 do
      Evision.Mat.roi(labels, {band + 1, band + 1, inner_width, inner_height})
    end
  end

  defp interior_px(true, label, area_px, %Evision.Mat{} = interior) when area_px >= 8 do
    interior
    |> Evision.compare(label, Evision.Constant.cv_CMP_EQ())
    |> Evision.countNonZero()
  end

  defp interior_px(_touches_edge?, _label, _area_px, _interior), do: 0

  defp component_image(labels, label, component) do
    labels
    |> Evision.Mat.roi({
      component.x_px,
      component.y_px,
      component.width_px,
      component.height_px
    })
    |> Evision.compare(label, Evision.Constant.cv_CMP_EQ())
    |> Evision.Mat.to_binary()
    |> Nx.from_binary(:u8)
    |> Nx.reshape({component.height_px, component.width_px})
  end

  defp decimal?(%{clipped?: true}, _tallest), do: false

  defp decimal?(component, tallest) do
    tallest > 0 and component.height_px <= 0.35 * tallest and
      component.width_px <= 0.35 * tallest and component.area_px < 70
  end
end
