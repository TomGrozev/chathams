defmodule Chathams.LedgerFixtures do
  @moduledoc """
  Test helpers for ledger records that no single context call creates.
  """

  alias Chathams.Ledger
  alias Chathams.Ledger.Payment
  alias Chathams.Ledger.Purchase
  alias Chathams.Ledger.Row
  alias Chathams.Repo
  alias Chathams.Scan.{BoxRead, PageRead, RowRead}
  alias Chathams.Scans
  alias Chathams.Scans.Page
  alias Chathams.ScansFixtures

  import Ecto.Query

  @doc """
  Ingests and posts a one-page scan with one printed row for `staff` and one
  price box.

  Returns the posted scan and the purchase.
  """
  @spec posted_scan(Chathams.Accounts.Staff.t(), String.t(), map()) ::
          {Chathams.Scans.Scan.t(), Purchase.t()}
  def posted_scan(staff, amount \\ "10.00", attrs \\ %{}) do
    scan = post_scan(staff, amount, nil, attrs)
    {scan, purchase(scan)}
  end

  @doc """
  Posts a one-page scan with one price box and one cash paid box.

  Returns the posted scan, the purchase and the cash payment.
  """
  @spec posted_scan_with_cash(Chathams.Accounts.Staff.t(), String.t(), String.t()) ::
          {Chathams.Scans.Scan.t(), Purchase.t(), Payment.t()}
  def posted_scan_with_cash(staff, amount \\ "10.00", cash_amount \\ "4.00") do
    scan = post_scan(staff, amount, cash_amount, %{})
    {scan, purchase(scan), payment(scan)}
  end

  defp post_scan(staff, amount, cash_amount, attrs) do
    attrs =
      attrs
      |> Map.put_new(:collected_on, ~D[2026-11-01])
      |> Map.put_new(:status, "reading")

    scan = ScansFixtures.scan_fixture(attrs)
    :ok = Scans.record_reading(scan, [page(staff.sid, amount, cash_amount)])
    scan = Scans.get_scan_with_pages!(scan.id)

    {:ok, scan} = Ledger.ingest_scan(scan)
    {:ok, posted} = Ledger.post_scan(scan)
    posted
  end

  defp purchase(scan) do
    Repo.one(
      from p in Purchase,
        join: r in Row,
        on: r.id == p.row_id,
        join: pg in Page,
        on: pg.id == r.page_id,
        where: pg.scan_id == ^scan.id and p.number == 1,
        select: p
    )
  end

  defp payment(scan) do
    Repo.one(
      from pay in Payment,
        join: r in Row,
        on: r.id == pay.row_id,
        join: pg in Page,
        on: pg.id == r.page_id,
        where: pg.scan_id == ^scan.id,
        select: pay
    )
  end

  defp page(sid, amount, cash_amount) do
    %PageRead{
      number: 1,
      status: :ok,
      image: <<137, 80, 78, 71, 1>>,
      width_px: 2480,
      height_px: 3508,
      dpi: 300,
      template: Chathams.Sheet.Template,
      template_version: 1,
      markers: [],
      rows: [row(sid, amount, cash_amount)]
    }
  end

  defp row(sid, amount, cash_amount) do
    %RowRead{
      number: 1,
      kind: :printed,
      sid: sid,
      sid_source: :qr_code,
      cells: [],
      boxes: [box(amount) | cash_boxes(cash_amount)]
    }
  end

  defp cash_boxes(nil), do: []
  defp cash_boxes(amount), do: [cash_box(amount)]

  defp box(amount) do
    %BoxRead{
      kind: :price_box,
      number: 1,
      amount: Decimal.new(amount),
      characters: [%{char: "1", score: 0.99, x_px: 0}],
      score: 0.99,
      cuts: [],
      crop: <<1, 2, 3>>
    }
  end

  defp cash_box(amount) do
    %BoxRead{
      kind: :cash_paid_box,
      number: 1,
      amount: Decimal.new(amount),
      characters: [%{char: "4", score: 0.99, x_px: 0}],
      score: 0.99,
      cuts: [],
      crop: <<1, 2, 3>>
    }
  end
end
