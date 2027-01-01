defmodule ChathamsWeb.StatementComponentsTest do
  use ChathamsWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Chathams.Ledger.Payment
  alias ChathamsWeb.StatementComponents

  test "shows the year on dates and the time on a reminder" do
    statement = %{
      staff: %{sid: "ABC1234", first_name: "Ada", last_name: "Lovelace"},
      balance: Decimal.new("20.00"),
      entries: [
        %{
          collected_on: ~D[2026-11-01],
          purchases: [%{number: 1, amount: Decimal.new("20.00")}],
          payments: [
            %Payment{
              method: "bank_transfer",
              amount: Decimal.new("5.00"),
              received_on: ~D[2026-10-21],
              row_id: nil
            }
          ],
          adjustments: [],
          claims: [],
          reminders: [
            %{
              sent_on: ~D[2026-11-09],
              sent_at: ~U[2026-11-09 08:05:00Z],
              level: :normal,
              balance: Decimal.new("20.00")
            }
          ],
          closing_balance: Decimal.new("20.00")
        }
      ]
    }

    html = render_component(&StatementComponents.statement/1, statement: statement)

    assert html =~ "1 November 2026"
    assert html =~ "21 October 2026"
    assert html =~ "9 November 2026, 08:05"
  end
end
