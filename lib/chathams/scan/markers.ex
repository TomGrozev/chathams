defmodule Chathams.Scan.Markers do
  @moduledoc """
  Finds the four ArUco markers on a rendered page and straightens the page to
  the template.

  The markers are the 4x4 ArUco ids 0 to 3 at the template corners. Locating
  and straightening are page geometry only: neither reads a row, a box or a QR
  code.

  Deliberately does not decide what a missing marker means for the scan. The
  reader turns it into `status: :missing_markers`; the ledger turns that into a
  page flag.
  """

  alias Chathams.Scan.PageRead
  alias Evision.ArUco.ArucoDetector
  alias Evision.ArUco.DetectorParameters

  @doc """
  Finds the markers of `image`, using the marker rectangles of `template`.

  Returns the found markers in id order, each with its centre in pixels of
  `image`. Fewer than four is an expected result, not an error: the page
  cannot be straightened and the reader records it.
  """
  @spec locate(image :: binary(), template :: module()) :: [PageRead.marker()]
  def locate(image, template) when is_binary(image) do
    mat = decode(image)
    dictionary = Evision.ArUco.getPredefinedDictionary(Evision.Constant.cv_DICT_4X4_50())
    params = DetectorParameters.detectorParameters()

    detector =
      ArucoDetector.arucoDetector(dictionary: dictionary, detectorParams: params)

    {corners, ids, _rejected} = ArucoDetector.detectMarkers(detector, mat)

    ids =
      case ids do
        %Evision.Mat{} -> Evision.Mat.to_nx(ids) |> Nx.to_flat_list()
        _ -> []
      end

    corners
    |> Enum.zip(ids)
    |> Enum.map(fn {corner, id} ->
      points = Evision.Mat.to_binary(corner) |> Nx.from_binary({:f, 32}) |> Nx.reshape({4, 2})

      %{
        id: id,
        x: points |> Nx.slice([0, 0], [4, 1]) |> Nx.sum() |> Nx.to_number() |> then(&(&1 / 4)),
        y: points |> Nx.slice([0, 1], [4, 1]) |> Nx.sum() |> Nx.to_number() |> then(&(&1 / 4))
      }
    end)
    |> Enum.filter(&(is_integer(&1.id) and &1.id in 0..3))
    |> Enum.sort_by(& &1.id)
    |> then(fn markers ->
      _ = template
      markers
    end)
  end

  @doc """
  Rotates, scales and shifts the page so its four markers land on the template
  marker rectangles.

  Returns the straightened page as an 8-bit greyscale PNG, or
  `{:error, :markers_not_found}` when `markers` does not hold all four ids.
  """
  @spec straighten(image :: binary(), markers :: [PageRead.marker()], template :: module()) ::
          {:ok, binary()} | {:error, :markers_not_found}
  def straighten(image, markers, template) when is_binary(image) do
    markers = Enum.sort_by(markers, & &1.id)

    if Enum.map(markers, & &1.id) != [0, 1, 2, 3] do
      {:error, :markers_not_found}
    else
      mat = decode(image)
      {height, width} = Evision.Mat.shape(mat)
      scale = pixels_per_mm(markers, template)
      page = template.page()
      target_width = round(page.width_mm * scale)
      target_height = round(page.height_mm * scale)

      source =
        markers
        |> Enum.map(fn marker -> [marker.x, marker.y] end)
        |> Nx.tensor(type: :f32)
        |> Nx.reshape({4, 1, 2})
        |> Evision.Mat.from_nx()

      destination =
        template.markers()
        |> Enum.sort_by(& &1.id)
        |> Enum.map(fn rect ->
          [(rect.x_mm + rect.width_mm / 2) * scale, (rect.y_mm + rect.height_mm / 2) * scale]
        end)
        |> Nx.tensor(type: :f32)
        |> Nx.reshape({4, 1, 2})
        |> Evision.Mat.from_nx()

      transform = Evision.getPerspectiveTransform(source, destination)

      warped =
        Evision.warpPerspective(mat, transform, {target_width, target_height},
          flags: Evision.Constant.cv_INTER_LINEAR(),
          borderMode: Evision.Constant.cv_BORDER_CONSTANT(),
          borderValue: 255
        )

      _ = {width, height}
      {:ok, encode(warped)}
    end
  end

  # The marker centres are 273 mm apart horizontally and 186 mm apart
  # vertically on every template page. The measured distance gives the scan's
  # density, which keeps straighten independent of the canvas it came from.
  defp pixels_per_mm(markers, template) do
    by_id = Map.new(markers, &{&1.id, &1})
    [m0, m1, _m2, m3] = Enum.sort_by(template.markers(), & &1.id)

    horizontal_mm = centre(m1).x_mm - centre(m0).x_mm
    vertical_mm = centre(m3).y_mm - centre(m0).y_mm

    horizontal =
      (distance(by_id[0], by_id[1]) + distance(by_id[3], by_id[2])) / (2 * horizontal_mm)

    vertical =
      (distance(by_id[0], by_id[3]) + distance(by_id[1], by_id[2])) / (2 * vertical_mm)

    (horizontal + vertical) / 2
  end

  defp centre(rect),
    do: %{x_mm: rect.x_mm + rect.width_mm / 2, y_mm: rect.y_mm + rect.height_mm / 2}

  defp distance(a, b), do: :math.sqrt((a.x - b.x) ** 2 + (a.y - b.y) ** 2)

  defp decode(image), do: Evision.imdecode(image, Evision.Constant.cv_IMREAD_GRAYSCALE())

  defp encode(mat) do
    {height, width} = Evision.Mat.shape(mat)

    # Image.from_nx!/1 reads the first dimension as the row length, so a
    # row-major height x width buffer reshapes to width x height and needs no
    # transpose.
    mat
    |> Evision.Mat.to_binary()
    |> Nx.from_binary(:u8)
    |> Nx.reshape({width, height})
    |> Nx.new_axis(-1)
    |> Image.from_nx!()
    |> Image.write!(:memory, suffix: ".png")
  end
end
