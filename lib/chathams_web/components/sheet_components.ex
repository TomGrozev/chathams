defmodule ChathamsWeb.SheetComponents do
  @moduledoc """
  Renders ledger sheet pages from `Chathams.Sheet.Template` geometry.

  Every printed position comes from the template in millimetres, so the print
  view and the scan reader share one source of truth.
  """

  use Phoenix.Component
  import Phoenix.HTML, only: [raw: 1]

  alias Chathams.Sheet.Template
  alias Chathams.Sheet.TextFit

  @qr_error_correction :m

  # Full font size in points and line height of each kind of text.
  @type_scale %{
    title: {19.0, 1.0},
    tagline: {9.0, 1.2},
    instruction: {9.0, 1.2},
    column_heading: {8.0, 1.2},
    name: {11.0, 1.15},
    blank_row_instruction: {7.0, 1.1},
    footer: {7.0, 1.2}
  }

  attr :pages, :list, required: true
  attr :settings, :map, required: true
  attr :id, :string, default: "ledger-sheet"

  @spec ledger_sheet(map()) :: Phoenix.LiveView.Rendered.t()
  def ledger_sheet(assigns) do
    ~H"""
    <div id={@id} class="ledger-sheet">
      <style>
        <%!-- Atkinson Hyperlegible slashes its zero, and staff could copy a slashed
        zero into a box, so digits come from Inter. Inter also prints the letters that
        Atkinson Hyperlegible lacks, such as the macron vowels. The paths are plain
        because verified routes here would tie the router into a compile-time cycle. --%>
        @font-face { font-family: "Ledger Digits"; font-weight: 400; unicode-range: U+30-39;
          src: url("/fonts/Inter-Regular.ttf") format("truetype"); }
        @font-face { font-family: "Ledger Digits"; font-weight: 700; unicode-range: U+30-39;
          src: url("/fonts/Inter-Bold.ttf") format("truetype"); }
        @font-face { font-family: "Ledger Text"; font-weight: 400;
          src: url("/fonts/AtkinsonHyperlegible-Regular.ttf") format("truetype"); }
        @font-face { font-family: "Ledger Text"; font-weight: 700;
          src: url("/fonts/AtkinsonHyperlegible-Bold.ttf") format("truetype"); }
        @font-face { font-family: "Ledger Fallback"; font-weight: 400;
          src: url("/fonts/Inter-Regular.ttf") format("truetype"); }
        @font-face { font-family: "Ledger Fallback"; font-weight: 700;
          src: url("/fonts/Inter-Bold.ttf") format("truetype"); }
        .ledger-sheet { background: #fff; color: #000; }
        .ledger-sheet * { box-sizing: border-box; }
        .ledger-page { position: relative; overflow: hidden; width: 297mm; height: 210mm;
          background: #fff; color: #000; margin: 0 auto; }
        <%!-- geometricPrecision keeps the browser from rounding letter widths to whole
        pixels, so lines are as long as Chathams.Sheet.TextFit expects. --%>
        .ledger-sheet p { margin: 0; text-rendering: geometricPrecision;
          font-family: "Ledger Digits", "Ledger Text", "Ledger Fallback", sans-serif; }
        .ledger-marker { position: absolute; }
        <%!-- Nothing is clipped: TextFit keeps the lines inside the slot, and clipping
        would cut the upper accent off a letter such as ễ. --%>
        .ledger-text { position: absolute; overflow-wrap: anywhere; }
        .ledger-title { font-weight: 700; }
        .ledger-instruction-lead { font-weight: 700; }
        .ledger-column-heading { font-weight: 700; }
        .ledger-name { font-weight: 700; }
        .ledger-sid { font-size: 9pt; letter-spacing: 0.14em; line-height: 1; }
        .ledger-box { position: absolute; border: 0.3mm solid #b0b0b0; }
        .ledger-sid-cell { position: absolute; border: 0.3mm solid #b0b0b0; }
        .ledger-qr { position: absolute; }
        .ledger-qr svg { display: block; width: 100%; height: 100%; }
        .ledger-preview { overflow: auto; max-width: 100%; }
        @media print {
          @page { size: A4 landscape; margin: 0; }
          .ledger-preview { overflow: visible; max-width: none; }
          .ledger-sheet { margin: 0; }
          .ledger-page { margin: 0; break-after: page; }
          .ledger-page:last-child { break-after: auto; }
        }
      </style>

      <div
        :for={page <- @pages}
        class="ledger-page"
        data-page
        style={"width: #{Template.page().width_mm}mm; height: #{Template.page().height_mm}mm"}
      >
        <svg
          :for={marker <- Template.markers()}
          class="ledger-marker"
          data-rect
          data-kind="aruco_marker"
          data-id={marker.id}
          style={rect_style(marker)}
          viewBox="0 0 6 6"
          shape-rendering="crispEdges"
          aria-hidden="true"
        >
          <rect x="0" y="0" width="6" height="6" fill="#000" />
          <rect
            :for={{x, y} <- white_marker_cells(marker.id)}
            x={x}
            y={y}
            width="1"
            height="1"
            fill="#fff"
          />
        </svg>

        <p
          class="ledger-text ledger-title"
          data-rect
          data-kind="text"
          data-slot="sheet_title"
          style={text_style(Template.title_slot(), :title, [{:bold, @settings.sheet_title}])}
        >
          {@settings.sheet_title}
        </p>

        <p
          class="ledger-text ledger-tagline"
          data-rect
          data-kind="text"
          data-slot="sheet_tagline"
          style={text_style(Template.tagline_slot(), :tagline, [{:regular, @settings.sheet_tagline}])}
        >
          {@settings.sheet_tagline}
        </p>

        <p
          :for={slot <- Template.instruction_slots()}
          class="ledger-text ledger-instruction"
          data-rect
          data-kind="text"
          data-slot={slot.slot}
          style={
            text_style(slot, :instruction, [
              {:bold, Map.fetch!(@settings, slot.lead)}
              | Enum.map(slot.body, &{:regular, Map.fetch!(@settings, &1)})
            ])
          }
        >
          <span class="ledger-instruction-lead">{Map.fetch!(@settings, slot.lead)}</span>{" "}
          <span>{Enum.map_join(slot.body, " ", &Map.fetch!(@settings, &1))}</span>
        </p>

        <p
          :for={slot <- Template.heading_slots()}
          class="ledger-text ledger-column-heading"
          data-rect
          data-kind="text"
          data-slot={slot.slot}
          style={text_style(slot, :column_heading, [{:bold, Map.fetch!(@settings, slot.slot)}])}
        >
          {Map.fetch!(@settings, slot.slot)}
        </p>

        <%= for {row, row_number} <- Enum.with_index(page, 1) do %>
          <%= if row.kind == :staff do %>
            <div
              class="ledger-qr"
              data-rect
              data-kind="qr_code"
              data-row={row_number}
              data-sid={row.staff.sid}
              style={rect_style(Template.qr_code(row_number))}
            >
              {raw(qr_svg(row.staff.sid))}
            </div>
            <p
              class="ledger-text ledger-name"
              data-rect
              data-kind="name"
              data-row={row_number}
              style={
                text_style(Template.name_slot(row_number), :name, [{:bold, staff_name(row.staff)}])
              }
            >
              {staff_name(row.staff)}
            </p>
            <p
              class="ledger-text ledger-sid"
              data-rect
              data-kind="sid"
              data-row={row_number}
              style={rect_style(Template.sid_slot(row_number))}
            >
              {row.staff.sid}
            </p>
          <% else %>
            <div
              :for={cell <- Template.sid_cells(row_number)}
              class="ledger-sid-cell"
              data-rect
              data-kind="sid_cell"
              data-row={row_number}
              data-cell={cell.cell}
              style={rect_style(cell)}
            >
            </div>
            <p
              class="ledger-text ledger-blank-instruction"
              data-rect
              data-kind="blank_row_instruction"
              data-row={row_number}
              style={
                text_style(Template.blank_row_instruction(row_number), :blank_row_instruction, [
                  {:regular, @settings.sheet_blank_row_instruction}
                ])
              }
            >
              {@settings.sheet_blank_row_instruction}
            </p>
          <% end %>

          <div
            :for={box <- Template.price_boxes(row_number)}
            class="ledger-box"
            data-rect
            data-kind="price_box"
            data-row={row_number}
            data-box={box.box}
            style={rect_style(box)}
          >
          </div>
          <div
            :for={box <- Template.cash_paid_boxes(row_number)}
            class="ledger-box"
            data-rect
            data-kind="cash_paid_box"
            data-row={row_number}
            data-box={box.box}
            style={rect_style(box)}
          >
          </div>
        <% end %>

        <p
          :for={slot <- Template.footer_slots()}
          class="ledger-text ledger-footer"
          data-rect
          data-kind="text"
          data-slot={slot.slot}
          style={text_style(slot, :footer, [{:regular, Map.fetch!(@settings, slot.slot)}])}
        >
          {Map.fetch!(@settings, slot.slot)}
        </p>
      </div>
    </div>
    """
  end

  defp qr_svg(sid) do
    sid
    |> EQRCode.encode(@qr_error_correction)
    |> EQRCode.svg(viewbox: true, background_color: "#ffffff", color: "#000000")
  end

  defp white_marker_cells(id) do
    for {row, y} <- Enum.with_index(Template.marker_bits(id), 1),
        {"1", x} <- Enum.with_index(String.graphemes(row), 1) do
      {x, y}
    end
  end

  defp staff_name(staff), do: staff.full_name || "#{staff.first_name} #{staff.last_name}"

  defp text_style(rect, kind, runs) do
    {points, line_height} = Map.fetch!(@type_scale, kind)
    size = TextFit.font_size(runs, rect, points: points, line_height: line_height)
    "#{rect_style(rect)}; font-size: #{size}pt; line-height: #{line_height}"
  end

  defp rect_style(rect) do
    "left: #{rect.x_mm}mm; top: #{rect.y_mm}mm; width: #{rect.width_mm}mm; height: #{rect.height_mm}mm"
  end
end
