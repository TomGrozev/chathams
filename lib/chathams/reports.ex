defmodule Chathams.Reports do
  @moduledoc """
  The admin reports, the staff statement and the home summary.

  Every balance figure here comes from `Chathams.Ledger.balances/1`, the one
  balance query, so an excluded page drops out of every report for free. The
  transaction reports apply the same rule: a payment whose row sits on an
  excluded page never counts.

  A report read is in the shape the admin pages and their CSV downloads need:
  rows carry Decimals and records, never pre-formatted text, so the page and
  the CSV can be built from the same rows.
  """

  import Ecto.Query, warn: false

  alias Chathams.Accounts
  alias Chathams.Accounts.Staff
  alias Chathams.Claims
  alias Chathams.Ledger
  alias Chathams.Ledger.{Adjustment, CashCount, Payment, Purchase}
  alias Chathams.Ledger.Row
  alias Chathams.Reminders
  alias Chathams.Repo
  alias Chathams.Scans
  alias Chathams.Scans.Page
  alias Chathams.Scans.Scan
  alias Chathams.Settings

  @posted_statuses ~w(posted expired)
  @posting_review_states ~w(confirmed saved)

  @doc """
  The admin reports, as `{name, label}` in the order the pages list them.
  """
  @spec reports() :: [{String.t(), String.t()}]
  def reports do
    [
      {"balances", "Balances"},
      {"collections", "Collections"},
      {"payments", "Payments"},
      {"adjustments", "Adjustments"}
    ]
  end

  @typedoc "One staff member's balance in the Balances report."
  @type balance_row :: %{
          staff: Staff.t(),
          balance: Decimal.t(),
          active: boolean(),
          above_limit: boolean()
        }

  @typedoc "One collection's takings in the Collections report."
  @type collection_row :: %{
          collected_on: Date.t(),
          scans: non_neg_integer(),
          purchases: non_neg_integer(),
          total: Decimal.t()
        }

  @typedoc "One cash count and the cash paid since the previous count."
  @type cash_count_row :: %{
          cash_count: CashCount.t(),
          cash_since_previous: Decimal.t(),
          difference: Decimal.t()
        }

  @typedoc "The Payments report: its rows, their totals and the cash reconciliation."
  @type payment_report :: %{
          payments: [Payment.t()],
          totals: %{cash: Decimal.t(), bank_transfer: Decimal.t(), all: Decimal.t()},
          cash_counts: [cash_count_row()]
        }

  @typedoc "The Adjustments report: its rows and their signed total."
  @type adjustment_report :: %{adjustments: [Adjustment.t()], total: Decimal.t()}

  @typedoc """
  One collection of a staff member's statement: its records, its claims, the
  reminders sent into it and the balance after it. `collected_on` nil is the
  open stretch since the last collection.
  """
  @type statement_entry :: %{
          collected_on: Date.t() | nil,
          purchases: [Purchase.t()],
          payments: [Payment.t()],
          adjustments: [Adjustment.t()],
          claims: [Chathams.Claims.PaymentClaim.t()],
          reminders: [Chathams.Reminders.Reminder.t()],
          closing_balance: Decimal.t()
        }

  @typedoc "The staff statement."
  @type statement :: %{
          staff: Staff.t(),
          balance: Decimal.t(),
          entries: [statement_entry()]
        }

  @typedoc "The four numbers the home page shows."
  @type home :: %{
          total_owed: Decimal.t(),
          above_limit: non_neg_integer(),
          scans_in_review: non_neg_integer(),
          pending_claims: non_neg_integer()
        }

  @doc """
  Returns the Balances report: every staff member whose balance is not zero,
  highest first.

  `as_of` is inclusive; nil means everything to date. Inactive staff stay in
  the report and are marked, but never as above the limit: `Chathams.Reminders.above_limit?/4`
  judges the balance less pending claims, and only active staff can be above
  the limit, so the home page's count matches the rows marked here.
  """
  @spec balances(Date.t() | nil) :: [balance_row()]
  def balances(as_of \\ nil) do
    balances = Ledger.balances(as_of)
    pending = Claims.pending_totals()
    limit = Settings.get(:reminder_limit)

    Accounts.list_staff()
    |> Enum.flat_map(fn staff ->
      case Map.fetch(balances, staff.sid) do
        {:ok, balance} ->
          active = is_nil(staff.deactivated_at)

          [
            %{
              staff: staff,
              balance: balance,
              active: active,
              above_limit:
                Reminders.above_limit?(
                  staff,
                  balance,
                  Map.get(pending, staff.sid, zero()),
                  limit
                )
            }
          ]

        :error ->
          []
      end
    end)
    |> Enum.sort_by(& &1.balance, {:desc, Decimal})
  end

  @doc """
  Returns the Collections report, newest collection first.

  `from` and `to` bound the collection date, both inclusive; nil leaves that
  end open. A collection counts the posted scans on its date; its purchase
  count and total leave out excluded pages, like `Chathams.Ledger.balances/1`.
  """
  @spec collections(Date.t() | nil, Date.t() | nil) :: [collection_row()]
  def collections(from \\ nil, to \\ nil) do
    scan_counts =
      Repo.all(
        from s in Scan,
          where: s.status in ^@posted_statuses,
          group_by: s.collected_on,
          select: {s.collected_on, count(s.id)}
      )
      |> Map.new()

    purchase_totals =
      Repo.all(
        from pu in Purchase,
          join: r in Row,
          on: r.id == pu.row_id,
          join: p in Page,
          on: p.id == r.page_id,
          join: s in Scan,
          on: s.id == p.scan_id,
          where: is_nil(p.excluded_at) and s.status in ^@posted_statuses,
          where: pu.review_state in ^@posting_review_states,
          where: not is_nil(pu.amount),
          group_by: s.collected_on,
          select: {s.collected_on, count(pu.id), sum(pu.amount)}
      )
      |> Map.new(fn {date, purchases, total} -> {date, %{purchases: purchases, total: total}} end)

    scan_counts
    |> Map.keys()
    |> Enum.filter(&in_range?(&1, from, to))
    |> Enum.sort({:desc, Date})
    |> Enum.map(fn collected_on ->
      totals = Map.get(purchase_totals, collected_on, %{purchases: 0, total: zero()})

      %{
        collected_on: collected_on,
        scans: Map.fetch!(scan_counts, collected_on),
        purchases: totals.purchases,
        total: totals.total
      }
    end)
  end

  @doc """
  Returns the Payments report for a received-date range, oldest first.

  `from` and `to` bound `received_on`, both inclusive; nil leaves that end
  open. Cash and bank transfer totals cover exactly the rows shown. The cash
  reconciliation lists each cash count in the range with the cash paid since
  the previous count, wherever that count is, and the difference between the
  cash counted and those payments. The first count compares with every cash
  payment up to its date.
  """
  @spec payments(Date.t() | nil, Date.t() | nil) :: payment_report()
  def payments(from \\ nil, to \\ nil) do
    payments =
      from(pay in Payment,
        left_join: r in Row,
        on: r.id == pay.row_id,
        left_join: p in Page,
        on: p.id == r.page_id,
        where: is_nil(pay.row_id) or is_nil(p.excluded_at),
        order_by: [asc: pay.received_on, asc: pay.id],
        preload: [:staff, :recorded_by]
      )
      |> in_date_range(:received_on, from, to)
      |> Repo.all()

    %{
      payments: payments,
      totals: payment_totals(payments),
      cash_counts: cash_count_rows(from, to)
    }
  end

  @doc """
  Returns the Adjustments report for an entry-date range, newest first.

  `from` and `to` bound `entry_date`, both inclusive; nil leaves that end
  open. The total is the signed sum of the rows shown.
  """
  @spec adjustments(Date.t() | nil, Date.t() | nil) :: adjustment_report()
  def adjustments(from \\ nil, to \\ nil) do
    adjustments =
      from(a in Adjustment,
        order_by: [desc: a.entry_date, desc: a.id],
        preload: [:staff, :entered_by]
      )
      |> in_date_range(:entry_date, from, to)
      |> Repo.all()

    %{
      adjustments: adjustments,
      total: Enum.reduce(adjustments, zero(), &Decimal.add(&1.amount, &2))
    }
  end

  @doc """
  Returns one staff member's statement: their history by collection, the
  claims and reminders dated into each, and the running balance.

  The history and the closing balances come from `Chathams.Ledger.staff_history/1`,
  so the statement agrees with the portal and every report. A collection that
  holds only a claim or a reminder is kept, with the balance it closes at.
  Claims are listed by the date they were paid and reminders by the day they
  were sent.
  """
  @spec statement(Staff.t() | String.t()) :: statement()
  def statement(staff_or_sid) do
    staff = staff!(staff_or_sid)
    dates = Ledger.list_collections() |> Enum.map(& &1.collected_on) |> Enum.sort(Date)

    entries =
      staff
      |> Ledger.staff_history()
      |> Enum.map(&Map.merge(Map.from_struct(&1), %{claims: [], reminders: []}))
      |> Enum.into(%{}, &{&1.collected_on, &1})
      |> add_claims(Claims.list_claims(staff), dates, staff)
      |> add_reminders(Reminders.list_reminders(staff), dates, staff)
      |> Map.values()
      |> Enum.sort(&newest_first?(&1.collected_on, &2.collected_on))

    %{staff: staff, balance: Ledger.balance(staff), entries: entries}
  end

  @doc """
  Returns the home page numbers: the total owed, the active staff above the
  reminder limit, the scans in review and the pending claims.

  The total owed sums positive balances only, so credits do not reduce it.
  Every balance comes from `Chathams.Ledger.balances/1`.
  """
  @spec home() :: home()
  def home do
    balances = Ledger.balances()
    pending = Claims.pending_totals()
    limit = Settings.get(:reminder_limit)

    %{
      total_owed:
        balances
        |> Map.values()
        |> Enum.filter(&(Decimal.compare(&1, zero()) == :gt))
        |> Enum.reduce(zero(), &Decimal.add/2),
      above_limit:
        Enum.count(Accounts.list_staff(), fn staff ->
          Reminders.above_limit?(
            staff,
            Map.get(balances, staff.sid, zero()),
            Map.get(pending, staff.sid, zero()),
            limit
          )
        end),
      scans_in_review: Scans.count_in_review(),
      pending_claims: Claims.count_pending()
    }
  end

  ## Helpers

  defp staff!(%Staff{} = staff), do: staff
  defp staff!(sid) when is_binary(sid), do: Accounts.get_staff!(sid)

  defp add_claims(entries, claims, dates, staff) do
    Enum.reduce(claims, entries, fn claim, acc ->
      key = closing_collection(dates, claim.paid_on)
      entry = Map.get_lazy(acc, key, fn -> empty_entry(key, staff) end)
      Map.put(acc, key, %{entry | claims: entry.claims ++ [claim]})
    end)
  end

  defp empty_entry(collected_on, staff) do
    %{
      collected_on: collected_on,
      purchases: [],
      payments: [],
      adjustments: [],
      claims: [],
      reminders: [],
      closing_balance: balance_at(staff, collected_on)
    }
  end

  defp add_reminders(entries, reminders, dates, staff) do
    Enum.reduce(reminders, entries, fn reminder, acc ->
      key = closing_collection(dates, reminder.sent_on)
      entry = Map.get_lazy(acc, key, fn -> empty_entry(key, staff) end)
      Map.put(acc, key, %{entry | reminders: entry.reminders ++ [reminder]})
    end)
  end

  defp balance_at(staff, nil), do: Ledger.balance(staff)
  defp balance_at(staff, date), do: Ledger.balance(staff, date)

  defp closing_collection(dates, date), do: Enum.find(dates, &(Date.compare(&1, date) != :lt))

  defp newest_first?(nil, nil), do: false
  defp newest_first?(nil, _date), do: true
  defp newest_first?(_date, nil), do: false
  defp newest_first?(left, right), do: Date.compare(left, right) == :gt

  defp payment_totals(payments) do
    Enum.reduce(payments, %{cash: zero(), bank_transfer: zero(), all: zero()}, fn payment, acc ->
      key = if payment.method == "cash", do: :cash, else: :bank_transfer

      acc
      |> Map.update!(key, &Decimal.add(&1, payment.amount))
      |> Map.update!(:all, &Decimal.add(&1, payment.amount))
    end)
  end

  defp cash_count_rows(from, to) do
    from(c in CashCount, order_by: [asc: c.counted_on, asc: c.id], preload: [:counted_by])
    |> Repo.all()
    |> Enum.map_reduce(nil, fn cash_count, previous_counted_on ->
      cash_since_previous = cash_paid_between(previous_counted_on, cash_count.counted_on)

      row = %{
        cash_count: cash_count,
        cash_since_previous: cash_since_previous,
        difference: Decimal.sub(cash_count.amount, cash_since_previous)
      }

      {row, cash_count.counted_on}
    end)
    |> elem(0)
    |> Enum.filter(&in_range?(&1.cash_count.counted_on, from, to))
  end

  defp cash_paid_between(previous_counted_on, counted_on) do
    query =
      from(pay in Payment,
        left_join: r in Row,
        on: r.id == pay.row_id,
        left_join: p in Page,
        on: p.id == r.page_id,
        where: pay.method == "cash",
        where: is_nil(pay.row_id) or is_nil(p.excluded_at),
        where: pay.received_on <= ^counted_on,
        select: sum(pay.amount)
      )

    query =
      if previous_counted_on,
        do: where(query, [pay], pay.received_on > ^previous_counted_on),
        else: query

    Repo.one(query) || zero()
  end

  defp in_date_range(query, _field, nil, nil), do: query
  defp in_date_range(query, field, from, nil), do: where(query, [x], field(x, ^field) >= ^from)
  defp in_date_range(query, field, nil, to), do: where(query, [x], field(x, ^field) <= ^to)

  defp in_date_range(query, field, from, to),
    do: where(query, [x], field(x, ^field) >= ^from and field(x, ^field) <= ^to)

  defp in_range?(_date, nil, nil), do: true
  defp in_range?(date, from, nil), do: Date.compare(date, from) != :lt
  defp in_range?(date, nil, to), do: Date.compare(date, to) != :gt

  defp in_range?(date, from, to),
    do: Date.compare(date, from) != :lt and Date.compare(date, to) != :gt

  defp zero, do: Decimal.new("0.00")
end
