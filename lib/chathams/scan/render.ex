defmodule Chathams.Scan.Render do
  @moduledoc """
  Renders the pages of a scan PDF to greyscale images.

  Every page is rendered at 300 dpi in 8-bit greyscale, because the ink
  threshold and the component rules assume that density. Page images are
  encoded as PNG binaries so they can be stored without the original PDF.

  Deliberately does not rotate, crop, threshold, save or understand the page
  content. Rendering is the only concern.
  """

  @dpi 300

  @typedoc """
  One rendered page: its page number, its 8-bit greyscale PNG image, and the
  image size in pixels.
  """
  @type page :: %{
          number: pos_integer(),
          image: binary(),
          width_px: pos_integer(),
          height_px: pos_integer()
        }

  @doc """
  Renders every page of `pdf`.

  Options:

    * `:dpi` - the render density, default `Chathams.Scan.Render.dpi/0`. The
      reader always uses 300; seam-1 tests may render lower to run faster.

  Returns the pages in page order, or `{:error, reason}` when the PDF cannot
  be opened or a page cannot be rendered.
  """
  @spec pages(pdf :: binary(), opts :: keyword()) ::
          {:ok, [page()]} | {:error, term()}
  def pages(pdf, opts \\ []) when is_binary(pdf) do
    dpi = Keyword.get(opts, :dpi, @dpi)
    path = Path.join(System.tmp_dir!(), "chathams-scan-#{System.unique_integer([:positive])}.pdf")

    try do
      File.write!(path, pdf)
      render_document(path, dpi)
    rescue
      error -> {:error, error}
    after
      File.rm(path)
    end
  end

  @doc """
  The render density that the ink rules expect, in dots per inch.
  """
  @spec dpi() :: pos_integer()
  def dpi, do: @dpi

  defp render_document(path, dpi) do
    with {:ok, document} <- PDFium.load_document(path),
         {:ok, count} <- PDFium.get_page_count(document) do
      pages =
        for index <- 0..(count - 1)//1 do
          {:ok, rgba, width, height} = PDFium.get_page_bitmap(document, index, dpi)
          {:ok, image} = encode_greyscale(rgba, width, height)
          %{number: index + 1, image: image, width_px: width, height_px: height}
        end

      PDFium.close_document(document)
      {:ok, pages}
    end
  end

  @doc false
  # Converts a PDFium RGBA bitmap to an 8-bit greyscale PNG. libvips does the
  # colour conversion; wrapping the bytes in Nx is the cheapest way in, and the
  # old Evision route fails because a three-dimensional Evision matrix reports
  # one channel to OpenCV. Nx image tensors are laid out width, height, band,
  # so the reshape is not the byte order it looks like.
  @spec encode_greyscale(rgba :: binary(), width :: pos_integer(), height :: pos_integer()) ::
          {:ok, binary()} | {:error, term()}
  def encode_greyscale(rgba, width, height) when is_binary(rgba) do
    {grey, _alpha} =
      rgba
      |> Nx.from_binary(:u8)
      |> Nx.reshape({width, height, 4})
      |> Image.from_nx!()
      |> Image.to_colorspace!(:bw)
      |> Image.split_alpha()

    Image.write(grey, :memory, suffix: ".png")
  end
end
