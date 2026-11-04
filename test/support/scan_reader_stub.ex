defmodule Chathams.Scan.ReaderStub do
  @moduledoc """
  A test double for the PDF reader.

  It returns one page read without rendering a PDF, so the background job tests
  run in milliseconds. A test changes the reply with
  `Application.put_env(:chathams, :scan_reader_result, ...)`.
  """

  alias Chathams.Scan.{BoxRead, CellRead, PageRead, RowRead}

  @spec read(binary(), module()) :: {:ok, [PageRead.t()]} | {:error, term()}
  def read(_pdf, _template) do
    case Application.get_env(:chathams, :scan_reader_result, {:ok, [page_read()]}) do
      {:raise, exception} -> raise exception
      result -> result
    end
  end

  @doc "The page read the stub returns by default."
  @spec page_read() :: PageRead.t()
  def page_read do
    %PageRead{
      number: 1,
      status: :ok,
      image: <<137, 80, 78, 71, 0, 1, 2, 3>>,
      width_px: 2480,
      height_px: 3508,
      dpi: 300,
      template: Chathams.Sheet.Template,
      template_version: 1,
      markers: [%{id: 0, x: 1.0, y: 2.0}, %{id: 1, x: 3.0, y: 4.0}],
      rows: [row_read()]
    }
  end

  defp row_read do
    %RowRead{
      number: 1,
      kind: :blank,
      sid: "ABC1234",
      sid_source: :sid_cells,
      cells: [
        %CellRead{position: 1, char: "A", score: 0.98, crop: <<1, 2, 3>>}
      ],
      boxes: [
        %BoxRead{
          kind: :price_box,
          number: 1,
          amount: Decimal.new("2.50"),
          characters: [%{char: "2", score: 0.99, x_px: 0}],
          score: 0.99,
          cuts: [],
          crop: <<4, 5, 6>>
        }
      ]
    }
  end
end
