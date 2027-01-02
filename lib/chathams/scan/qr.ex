defmodule Chathams.Scan.Qr do
  @moduledoc """
  Reads the QR code of a printed staff row.

  The sid of a printed row is encoded in the QR code at the row's template
  position. This module decodes one code from a straightened page.

  Deliberately does not match the sid to a staff member or a Directory entry,
  and does not treat an unreadable code as an error: the ledger flags such a
  row for a manual match.
  """

  @doc """
  Reads the QR code of row `row` on the straightened page `image`.

  The rectangle comes from `template`, in the millimetres of the straightened
  page. Returns the decoded sid in capitals, or `:unreadable` when no code
  decodes.
  """
  @spec read(image :: binary(), template :: module(), row :: pos_integer()) ::
          {:ok, String.t()} | :unreadable
  def read(image, template, row) when is_binary(image) do
    mat = Evision.imdecode(image, Evision.Constant.cv_IMREAD_GRAYSCALE())
    {height, width} = Evision.Mat.shape(mat)
    rect = template.qr_code(row)
    page = template.page()

    margin = round(2.0 / 25.4 * 300)
    x = max(0, round(rect.x_mm / page.width_mm * width) - margin)
    y = max(0, round(rect.y_mm / page.height_mm * height) - margin)
    w = min(round(rect.width_mm / page.width_mm * width) + 2 * margin, width - x)
    h = min(round(rect.height_mm / page.height_mm * height) + 2 * margin, height - y)

    region = Evision.Mat.roi(mat, {x, y, w, h})
    detector = Evision.QRCodeDetector.qrCodeDetector()

    case Evision.QRCodeDetector.detectAndDecode(detector, region) do
      {decoded, _points, _straight} when is_binary(decoded) ->
        case String.trim(decoded) do
          "" -> :unreadable
          sid -> {:ok, String.upcase(sid)}
        end

      _ ->
        :unreadable
    end
  end
end
