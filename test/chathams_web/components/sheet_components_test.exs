defmodule ChathamsWeb.SheetComponentsTest do
  use ChathamsWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Chathams.Accounts.Staff
  alias Chathams.Settings
  alias Chathams.Settings.Setting
  alias Chathams.Sheet

  @max_lengths %{
    sheet_title: 40,
    sheet_tagline: 80,
    sheet_instruction_1_lead: 30,
    sheet_instruction_1_body: 150,
    sheet_instruction_2_lead: 30,
    sheet_instruction_2_body: 150,
    sheet_instruction_3_lead: 30,
    sheet_instruction_3_body: 150,
    sheet_instruction_4_lead: 30,
    sheet_instruction_4_body: 150,
    sheet_purchases_heading: 20,
    sheet_cash_paid_heading: 20,
    sheet_blank_row_instruction: 80,
    sheet_footer_line_1: 60,
    sheet_footer_line_2: 100,
    sheet_portal_address: 120
  }

  test "prints a QR code with the sid on each staff row" do
    html = render_sheet([page_of([staff("ABC1234", "Ada", "Lovelace")])], Settings.default())

    assert [sid] = sids_from_qr(html)
    assert sid == "ABC1234"
  end

  test "prints seven sid cells on a blank row and none on a staff row" do
    page = page_of([staff("ABC1234", "Ada", "Lovelace")])
    html = render_sheet([page], Settings.default())

    assert count(html, ~r/data-kind="sid_cell"/) == 49
    assert count(html, ~r/data-kind="qr_code"/) == 1
  end

  test "prints every text slot from settings" do
    settings = %{
      Settings.default()
      | sheet_title: "Custom ledger",
        sheet_tagline: "Custom tagline"
    }

    html = render_sheet([page_of([staff("ABC1234", "Ada", "Lovelace")])], settings)

    assert html =~ "Custom ledger"
    assert html =~ "Custom tagline"
    assert html =~ settings.sheet_instruction_1_lead
    assert html =~ settings.sheet_instruction_1_body
    assert html =~ settings.sheet_blank_row_instruction
    assert html =~ settings.sheet_portal_address
  end

  test "the app serves every font the sheet prints with" do
    html = render_sheet([page_of([staff("ABC1234", "Ada", "Lovelace")])], Settings.default())
    urls = ~r/url\("([^"]+)"\)/ |> Regex.scan(html, capture: :all_but_first) |> List.flatten()

    for font <-
          ~w(AtkinsonHyperlegible-Regular AtkinsonHyperlegible-Bold Inter-Regular Inter-Bold) do
      assert url = Enum.find(urls, &(&1 =~ font)), "the sheet does not load #{font}"
      conn = get(build_conn(), url)

      assert response(conn, 200) != ""
      assert get_resp_header(conn, "content-type") == ["font/ttf"]
    end
  end

  test "maximum-length text keeps every rectangle inside the page and unshared" do
    max_settings = struct(Setting, Map.merge(Settings.defaults(), max_strings()))

    staff_page = page_of(for n <- 1..8, do: staff("TST#{n}00", "First#{n}", "Last#{n}"))
    blank_page = List.duplicate(%{kind: :blank}, 8)

    for page <- [staff_page, blank_page] do
      rects = rects_from_html(render_sheet([page], max_settings))

      assert Enum.all?(rects, &inside_page?/1), "a rectangle fell outside A4"
      assert_disjoint(rects)
    end
  end

  defp render_sheet(pages, settings) do
    render_component(&ChathamsWeb.SheetComponents.ledger_sheet/1,
      pages: pages,
      settings: settings
    )
  end

  defp page_of(staff) do
    [page] = Sheet.pages(staff)
    page
  end

  defp staff(sid, first_name, last_name) do
    %Staff{
      sid: sid,
      first_name: first_name,
      last_name: last_name,
      full_name: "#{first_name} #{last_name}"
    }
  end

  defp max_strings do
    Map.new(@max_lengths, fn {key, max} -> {key, String.duplicate("W", max)} end)
  end

  defp sids_from_qr(html) do
    ~r/data-sid="([A-Z0-9]+)"/
    |> Regex.scan(html)
    |> Enum.map(fn [_, sid] -> sid end)
  end

  defp count(html, regex) do
    regex |> Regex.scan(html) |> length()
  end

  defp rects_from_html(html) do
    ~r/data-rect[^>]*style="left: ([0-9.]+)mm; top: ([0-9.]+)mm; width: ([0-9.]+)mm; height: ([0-9.]+)mm"/
    |> Regex.scan(html)
    |> Enum.map(fn [_, x, y, width, height] ->
      %{
        x_mm: String.to_float(x),
        y_mm: String.to_float(y),
        width_mm: String.to_float(width),
        height_mm: String.to_float(height)
      }
    end)
  end

  defp inside_page?(rect) do
    rect.x_mm >= 0.0 and rect.y_mm >= 0.0 and
      rect.x_mm + rect.width_mm <= 297.0 + 0.001 and
      rect.y_mm + rect.height_mm <= 210.0 + 0.001
  end

  defp assert_disjoint(rects) do
    rects
    |> Enum.with_index()
    |> Enum.each(fn {a, index} ->
      for b <- Enum.drop(rects, index + 1) do
        refute overlap?(a, b), "#{inspect(a)} overlaps #{inspect(b)}"
      end
    end)
  end

  defp overlap?(a, b) do
    a.x_mm < b.x_mm + b.width_mm - 0.001 and
      b.x_mm < a.x_mm + a.width_mm - 0.001 and
      a.y_mm < b.y_mm + b.height_mm - 0.001 and
      b.y_mm < a.y_mm + a.height_mm - 0.001
  end
end
