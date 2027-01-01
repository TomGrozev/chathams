defmodule ChathamsWeb.StatementComponentsTest do
  # Not async: the time zone test changes the global :time_zone setting.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Chathams.Ledger.Payment
  alias ChathamsWeb.StatementComponents

  test "shows the year on dates and the time on a reminder" do
    html =
      render_component(&StatementComponents.statement/1,
        statement: statement(~U[2026-11-09 08:05:00Z])
      )

    assert html =~ "1 November 2026"
    assert html =~ "21 October 2026"
    assert html =~ "9 November 2026, 08:05"
  end

  test "shows the reminder time in the configured time zone" do
    original = Application.get_env(:chathams, :time_zone)
    Application.put_env(:chathams, :time_zone, "Asia/Tokyo")

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:chathams, :time_zone)
        zone -> Application.put_env(:chathams, :time_zone, zone)
      end
    end)

    html =
      render_component(&StatementComponents.statement/1,
        statement: statement(~U[2026-11-09 08:05:00Z])
      )

    assert html =~ "9 November 2026, 17:05"
    refute html =~ "08:05"
  end

  defp statement(sent_at) do
    %{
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
              sent_at: sent_at,
              level: :normal,
              balance: Decimal.new("20.00")
            }
          ],
          closing_balance: Decimal.new("20.00")
        }
      ]
    }
  end
end
