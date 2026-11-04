defmodule Chathams.Sheet.Template do
  @moduledoc """
  The fixed millimetre geometry of one printed ledger sheet page.

  The print view lays a page out from these rectangles. Scan reading uses the
  same rectangles to cut price boxes, cash paid boxes and sid cells out of a
  scanned page, so the page and its reader cannot drift apart.
  """

  @page %{width_mm: 297.0, height_mm: 210.0, orientation: :landscape}
  @version 1
  @rows_per_page 8
  @marker_size_mm 10.0
  @marker_margin_mm 7.0
  @row_left_mm 7.0
  @row_top_mm 34.0
  @row_pitch_mm 19.5
  @row_width_mm 283.0
  @row_height_mm 17.0
  @lead_width_mm 62.0
  @lead_gap_mm 3.0
  @box_width_mm 14.0
  @box_height_mm 17.0
  @box_gap_mm 1.5
  @cash_gap_mm 4.0
  @price_boxes 12
  @cash_paid_boxes 2
  @sid_cell_width_mm 8.0
  @sid_cell_height_mm 10.0
  @sid_cell_gap_mm 1.0
  @sid_cells 7
  @qr_size_mm 14.0

  @aruco_bits %{
    0 => ~w(1011 0101 0011 0010),
    1 => ~w(0000 1111 1001 1010),
    2 => ~w(0011 0011 0010 1101),
    3 => ~w(1001 1001 0100 0110)
  }

  @type rect :: %{
          required(:kind) => atom(),
          required(:x_mm) => float(),
          required(:y_mm) => float(),
          required(:width_mm) => float(),
          required(:height_mm) => float(),
          optional(atom()) => term()
        }

  @doc "The A4 landscape page size in millimetres."
  @spec page() :: map()
  def page, do: @page

  @doc """
  The template version.

  It changes whenever a printed rectangle moves, so a stored page read records
  the geometry that cut it.
  """
  @spec version() :: pos_integer()
  def version, do: @version

  @doc "The number of rows on every page, printed or blank."
  @spec rows_per_page() :: pos_integer()
  def rows_per_page, do: @rows_per_page

  @doc "The number of price boxes on a row."
  @spec price_box_count() :: pos_integer()
  def price_box_count, do: @price_boxes

  @doc "The number of cash paid boxes on a row."
  @spec cash_paid_box_count() :: pos_integer()
  def cash_paid_box_count, do: @cash_paid_boxes

  @doc "The number of sid cells on a blank row."
  @spec sid_cell_count() :: pos_integer()
  def sid_cell_count, do: @sid_cells

  @doc "The ArUco 4x4 data bits for marker ids 0 to 3."
  @spec marker_bits(0..3) :: [String.t()]
  def marker_bits(id), do: Map.fetch!(@aruco_bits, id)

  @doc """
  The four ArUco markers: id 0 top left, 1 top right, 2 bottom right and
  3 bottom left. The square is the marker itself; the quiet zone sits outside
  it.
  """
  @spec markers() :: [rect()]
  def markers do
    right = @page.width_mm - @marker_margin_mm - @marker_size_mm
    bottom = @page.height_mm - @marker_margin_mm - @marker_size_mm

    [
      marker(0, @marker_margin_mm, @marker_margin_mm),
      marker(1, right, @marker_margin_mm),
      marker(2, right, bottom),
      marker(3, @marker_margin_mm, bottom)
    ]
  end

  @doc "The y position of a row band, counted from the top of the page."
  @spec row_y(pos_integer()) :: float()
  def row_y(row) when row in 1..@rows_per_page do
    @row_top_mm + (row - 1) * @row_pitch_mm
  end

  @doc "The eight row bands, one per printed or blank row."
  @spec row_bands() :: [rect()]
  def row_bands do
    for row <- 1..@rows_per_page do
      %{
        kind: :row_band,
        row: row,
        x_mm: @row_left_mm,
        y_mm: row_y(row),
        width_mm: @row_width_mm,
        height_mm: @row_height_mm
      }
    end
  end

  @doc "The twelve price boxes of a row, numbered 1 to 12."
  @spec price_boxes(pos_integer()) :: [rect()]
  def price_boxes(row) when row in 1..@rows_per_page do
    x = @row_left_mm + @lead_width_mm + @lead_gap_mm

    for box <- 1..@price_boxes do
      %{
        kind: :price_box,
        row: row,
        box: box,
        x_mm: x + (box - 1) * (@box_width_mm + @box_gap_mm),
        y_mm: row_y(row),
        width_mm: @box_width_mm,
        height_mm: @box_height_mm
      }
    end
  end

  @doc "The two cash paid boxes of a row, numbered 1 and 2."
  @spec cash_paid_boxes(pos_integer()) :: [rect()]
  def cash_paid_boxes(row) when row in 1..@rows_per_page do
    price_x = @row_left_mm + @lead_width_mm + @lead_gap_mm

    cash_x =
      price_x + @price_boxes * @box_width_mm + (@price_boxes - 1) * @box_gap_mm +
        @cash_gap_mm

    for box <- 1..@cash_paid_boxes do
      %{
        kind: :cash_paid_box,
        row: row,
        box: box,
        x_mm: cash_x + (box - 1) * (@box_width_mm + @box_gap_mm),
        y_mm: row_y(row),
        width_mm: @box_width_mm,
        height_mm: @box_height_mm
      }
    end
  end

  @doc "The seven sid cells of a blank row, numbered 1 to 7."
  @spec sid_cells(pos_integer()) :: [rect()]
  def sid_cells(row) when row in 1..@rows_per_page do
    for cell <- 1..@sid_cells do
      %{
        kind: :sid_cell,
        row: row,
        cell: cell,
        x_mm: @row_left_mm + (cell - 1) * (@sid_cell_width_mm + @sid_cell_gap_mm),
        y_mm: row_y(row),
        width_mm: @sid_cell_width_mm,
        height_mm: @sid_cell_height_mm
      }
    end
  end

  @doc "The QR code rectangle of a printed staff row."
  @spec qr_code(pos_integer()) :: rect()
  def qr_code(row) when row in 1..@rows_per_page do
    %{
      kind: :qr_code,
      row: row,
      x_mm: @row_left_mm,
      y_mm: row_y(row) + (@row_height_mm - @qr_size_mm) / 2,
      width_mm: @qr_size_mm,
      height_mm: @qr_size_mm
    }
  end

  @doc "The name text area of a printed staff row."
  @spec name_slot(pos_integer()) :: rect()
  def name_slot(row) when row in 1..@rows_per_page do
    %{
      kind: :name,
      row: row,
      x_mm: @row_left_mm + @qr_size_mm + @lead_gap_mm,
      y_mm: row_y(row) + 2.0,
      width_mm: 45.0,
      height_mm: 7.0
    }
  end

  @doc "The sid text area of a printed staff row."
  @spec sid_slot(pos_integer()) :: rect()
  def sid_slot(row) when row in 1..@rows_per_page do
    %{
      kind: :sid,
      row: row,
      x_mm: @row_left_mm + @qr_size_mm + @lead_gap_mm,
      y_mm: row_y(row) + 10.0,
      width_mm: 45.0,
      height_mm: 4.0
    }
  end

  @doc "The instruction below the sid cells of a blank row."
  @spec blank_row_instruction(pos_integer()) :: rect()
  def blank_row_instruction(row) when row in 1..@rows_per_page do
    %{
      kind: :blank_row_instruction,
      row: row,
      x_mm: @row_left_mm,
      y_mm: row_y(row) + @sid_cell_height_mm + 0.8,
      width_mm: @lead_width_mm,
      height_mm: @row_height_mm - @sid_cell_height_mm - 0.8
    }
  end

  @doc "The page title text slot."
  @spec title_slot() :: rect()
  def title_slot do
    %{
      kind: :text,
      slot: :sheet_title,
      x_mm: 22.0,
      y_mm: 7.5,
      width_mm: 115.0,
      height_mm: 7.0
    }
  end

  @doc "The page tagline text slot."
  @spec tagline_slot() :: rect()
  def tagline_slot do
    %{
      kind: :text,
      slot: :sheet_tagline,
      x_mm: 142.0,
      y_mm: 9.5,
      width_mm: 133.0,
      height_mm: 5.0
    }
  end

  @doc "The four instruction blocks, each with a lead and one or more body slots."
  @spec instruction_slots() :: [rect()]
  def instruction_slots do
    widths = instruction_widths()

    variants = [
      {:sheet_instruction_1, :sheet_instruction_1_lead, [:sheet_instruction_1_body]},
      {:sheet_instruction_2, :sheet_instruction_2_lead, [:sheet_instruction_2_body]},
      {:sheet_instruction_3, :sheet_instruction_3_lead, [:sheet_instruction_3_body]},
      {:sheet_instruction_4, :sheet_instruction_4_lead,
       [:sheet_instruction_4_body, :sheet_portal_address]}
    ]

    variants
    |> Enum.zip(widths)
    |> Enum.map(fn {{slot, lead, body}, {x, width}} ->
      %{
        kind: :text,
        slot: slot,
        lead: lead,
        body: body,
        x_mm: x,
        y_mm: 17.0,
        width_mm: width,
        height_mm: 12.0
      }
    end)
  end

  @doc "The Purchases and Cash paid column heading slots."
  @spec heading_slots() :: [rect()]
  def heading_slots do
    [
      %{
        kind: :text,
        slot: :sheet_purchases_heading,
        x_mm: 72.0,
        y_mm: 29.6,
        width_mm: 184.5,
        height_mm: 4.2
      },
      %{
        kind: :text,
        slot: :sheet_cash_paid_heading,
        x_mm: 260.5,
        y_mm: 29.6,
        width_mm: 29.5,
        height_mm: 4.2
      }
    ]
  end

  @doc "The two footer line slots."
  @spec footer_slots() :: [rect()]
  def footer_slots do
    [
      %{
        kind: :text,
        slot: :sheet_footer_line_1,
        x_mm: 22.0,
        y_mm: 196.8,
        width_mm: 115.0,
        height_mm: 4.5
      },
      %{
        kind: :text,
        slot: :sheet_footer_line_2,
        x_mm: 150.0,
        y_mm: 196.8,
        width_mm: 125.0,
        height_mm: 4.5
      }
    ]
  end

  @doc "Every fixed text slot on a page."
  @spec text_slots() :: [rect()]
  def text_slots do
    [title_slot(), tagline_slot()] ++ instruction_slots() ++ heading_slots() ++ footer_slots()
  end

  @doc "Every rectangle that is printed on every page, whatever the rows hold."
  @spec rectangles() :: [rect()]
  def rectangles do
    markers() ++ all_boxes() ++ text_slots()
  end

  @doc """
  The rectangles that a row adds to the page. A printed row has a QR code, a
  name and a sid; a blank row has seven sid cells and the blank-row instruction.
  Both kinds have the price boxes and the cash paid boxes.
  """
  @spec row_rectangles(pos_integer(), :staff | :blank) :: [rect()]
  def row_rectangles(row, :staff) do
    [qr_code(row), name_slot(row), sid_slot(row)] ++
      price_boxes(row) ++ cash_paid_boxes(row)
  end

  def row_rectangles(row, :blank) do
    sid_cells(row) ++ [blank_row_instruction(row)] ++ price_boxes(row) ++ cash_paid_boxes(row)
  end

  defp all_boxes do
    for row <- 1..@rows_per_page, reduce: [] do
      acc -> acc ++ price_boxes(row) ++ cash_paid_boxes(row)
    end
  end

  defp instruction_widths do
    left = 22.0
    total = 275.0 - left
    gap = 6.0
    unit = (total - 3 * gap) / 4.3

    first = unit * 1.3
    rest = unit

    [
      {left, first},
      {left + first + gap, rest},
      {left + first + rest + 2 * gap, rest},
      {left + first + 2 * rest + 3 * gap, rest}
    ]
  end

  defp marker(id, x, y) do
    %{
      kind: :aruco_marker,
      id: id,
      x_mm: x,
      y_mm: y,
      width_mm: @marker_size_mm,
      height_mm: @marker_size_mm
    }
  end
end
