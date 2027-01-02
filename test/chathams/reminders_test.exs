defmodule Chathams.RemindersTest do
  # Not async: Oban manual mode, the clock and the Swoosh test mailbox are
  # process-global.
  use Chathams.DataCase, async: false

  use Oban.Testing, repo: Chathams.Repo

  import Chathams.AccountsFixtures
  import Chathams.ClaimsFixtures
  import Chathams.LedgerFixtures
  import Chathams.ScansFixtures
  import ExUnit.CaptureLog
  import Swoosh.TestAssertions

  alias Chathams.Accounts
  alias Chathams.Clock
  alias Chathams.Ledger
  alias Chathams.Reminders
  alias Chathams.Reminders.{Email, Reminder, Worker}
  alias Chathams.Repo
  alias Chathams.Reports
  alias Chathams.Settings

  defmodule DeliveryStub do
    @moduledoc false

    @spec deliver(struct(), keyword()) :: no_return()
    def deliver(_email, _config), do: raise("smtp is down")
  end

  describe "delivery failures" do
    test "releases the reminder and records the failure when delivery raises" do
      staff =
        staff_fixture(%{
          first_name: "Ada",
          last_name: "Lovelace",
          email: "ada@example.com",
          not_in_directory: false
        })

      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      original = Application.get_env(:chathams, Chathams.Mailer)

      Application.put_env(
        :chathams,
        Chathams.Mailer,
        Keyword.put(original || [], :adapter, DeliveryStub)
      )

      on_exit(fn -> Application.put_env(:chathams, Chathams.Mailer, original) end)

      today(~D[2026-11-09])

      assert {:ok, %{sent: [], failed: [{failed, _reason}]}} =
               Reminders.send_due("http://localhost/")

      assert failed.sid == staff.sid
      assert Reminders.list_reminders(staff) == []
      assert Accounts.get_staff!(staff.sid).reminder_streak == 0
    end

    test "returns an error so Oban retries, and a retry sends only the reminders still missing" do
      first =
        staff_fixture(%{
          first_name: "Ada",
          last_name: "Lovelace",
          email: "ada@example.com",
          not_in_directory: false
        })

      second =
        staff_fixture(%{
          first_name: "Grace",
          last_name: "Hopper",
          email: "grace@example.com",
          not_in_directory: false
        })

      posted_scan(first, "20.00", %{collected_on: ~D[2026-11-01]})

      original = Application.get_env(:chathams, Chathams.Mailer)
      on_exit(fn -> Application.put_env(:chathams, Chathams.Mailer, original) end)

      today(~D[2026-11-09])
      assert :ok = run_daily()
      assert [%{sent_on: ~D[2026-11-09]}] = Reminders.list_reminders(first)

      assert_email_sent(fn email ->
        email.to == [{"Ada Lovelace", "ada@example.com"}]
      end)

      # The second staff member crosses the limit after the first reminder went
      # out, and delivery now fails for them part way through the run.
      posted_scan(second, "20.00", %{collected_on: ~D[2026-11-01]})

      Application.put_env(
        :chathams,
        Chathams.Mailer,
        Keyword.put(original || [], :adapter, DeliveryStub)
      )

      assert {:error, {:delivery_failed, [sid]}} = run_daily()
      assert sid == second.sid
      assert Reminders.list_reminders(second) == []
      assert length(Reminders.list_reminders(first)) == 1

      Application.put_env(:chathams, Chathams.Mailer, original)
      assert :ok = run_daily()

      assert_email_sent(fn email ->
        email.to == [{"Grace Hopper", "grace@example.com"}]
      end)

      assert [%{sent_on: ~D[2026-11-09]}] = Reminders.list_reminders(second)
      assert length(Reminders.list_reminders(first)) == 1
    end

    test "a run after an interruption sends only to staff not yet claimed" do
      first =
        staff_fixture(%{
          first_name: "Ada",
          last_name: "Lovelace",
          email: "ada@example.com",
          not_in_directory: false
        })

      second =
        staff_fixture(%{
          first_name: "Grace",
          last_name: "Hopper",
          email: "grace@example.com",
          not_in_directory: false
        })

      posted_scan(first, "20.00", %{collected_on: ~D[2026-11-01]})
      posted_scan(second, "20.00", %{collected_on: ~D[2026-11-01]})

      Repo.insert!(%Reminder{
        staff_sid: first.sid,
        sent_on: ~D[2026-11-09],
        sent_at: ~U[2026-11-09 08:00:00Z],
        balance: Decimal.new("20.00"),
        amount_due: Decimal.new("20.00"),
        level: :normal
      })

      today(~D[2026-11-09])
      assert :ok = run_daily()

      assert_email_sent(fn email ->
        assert email.to == [{"Grace Hopper", "grace@example.com"}]
      end)

      assert_no_email_sent()
      assert length(Reminders.list_reminders(first)) == 1
      assert [%{sent_on: ~D[2026-11-09]}] = Reminders.list_reminders(second)
    end

    test "backoff reads the Oban job and waits one hour" do
      assert Worker.backoff(build_job(Worker, %{})) == 3600
    end
  end

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    settings(reminder_limit: Decimal.new("9.00"), reminder_interval_weeks: 1, reminder_weekday: 1)

    on_exit(fn -> Application.delete_env(:chathams, Clock) end)
    :ok
  end

  describe "Email.reminder/1" do
    test "keeps line breaks in the reminder text and bank details" do
      staff = staff_fixture(%{first_name: "Ada", last_name: "Lovelace", email: "ada@example.com"})

      email =
        Email.reminder(%{
          staff: staff,
          level: :normal,
          text: "First line\nSecond line",
          balance: Decimal.new("12.40"),
          last_collection_total: Decimal.new("12.40"),
          claims: [],
          bank_details: "Bank: Chathams\nAcct: 12-3456",
          portal_url: "http://localhost/claims"
        })

      assert email.text_body =~ "First line\nSecond line"
      assert email.text_body =~ "Bank: Chathams\nAcct: 12-3456"
    end
  end

  describe "due?/2" do
    test "follows the weekday and the interval from settings" do
      settings(reminder_interval_weeks: 2, reminder_weekday: 1)

      assert Reminders.due?(~D[2026-11-09])
      refute Reminders.due?(~D[2026-11-02])
      refute Reminders.due?(~D[2026-11-10])
    end
  end

  describe "send_due/0" do
    test "sends one email on a due day and nothing on a second run" do
      staff =
        staff_fixture(%{
          first_name: "Ada",
          last_name: "Lovelace",
          email: "ada@example.com",
          not_in_directory: false
        })

      posted_scan(staff, "12.40", %{collected_on: ~D[2026-11-01]})
      claim_fixture(staff, %{amount: "2.00", paid_on: ~D[2026-11-01]})

      today(~D[2026-11-09])
      assert :ok = run_daily()

      assert_email_sent(fn email ->
        assert email.to == [{"Ada Lovelace", "ada@example.com"}]
        assert email.subject == "Your Chathams balance"
        assert email.text_body =~ "Balance: $12.40"
        assert email.text_body =~ "Last collection: $12.40"
        assert email.text_body =~ "$2.00 claimed on 1 November 2026"
        assert email.text_body =~ "use your sid as the payment reference"
        assert email.text_body =~ "http://localhost"
      end)

      assert [reminder] = Reminders.list_reminders(staff)
      assert reminder.level == :normal
      assert reminder.sent_on == ~D[2026-11-09]
      assert Decimal.equal?(reminder.amount_due, Decimal.new("10.40"))
      assert Decimal.equal?(reminder.balance, Decimal.new("12.40"))

      assert :ok = run_daily()
      assert_no_email_sent()
      assert Repo.aggregate(Reminder, :count) == 1
    end

    test "schedules the next due run and makes up a run missed while the app was down" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      today(~D[2026-11-09])
      assert :ok = run_daily()
      assert Repo.aggregate(Reminder, :count) == 1
      assert_enqueued(worker: Worker, args: %{"due_on" => "2026-11-16"})

      # The app was down on 2026-11-16, so the daily cron tick never ran. The
      # job scheduled before the outage runs late, on 2026-11-17.
      today(~D[2026-11-17])
      assert :ok = perform_job(Worker, %{"due_on" => "2026-11-16"})

      assert [newest, _older] = Reminders.list_reminders(staff)
      assert newest.sent_on == ~D[2026-11-16]
      assert_enqueued(worker: Worker, args: %{"due_on" => "2026-11-23"})

      # A later run for the same missed day sends nothing twice.
      today(~D[2026-11-18])
      assert :ok = perform_job(Worker, %{"due_on" => "2026-11-16"})
      assert Repo.aggregate(Reminder, :count) == 2
    end

    test "sends nothing on a day the schedule does not make due" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00")

      today(~D[2026-11-10])
      assert :ok = run_daily()

      assert_no_email_sent()
    end

    test "sends nothing when the current schedule no longer makes the queued due day due" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      # The job was queued for Monday under the old schedule; the admin has
      # since moved reminders to Tuesday.
      settings(reminder_weekday: 2, reminder_interval_weeks: 1)
      today(~D[2026-11-10])

      assert :ok = perform_job(Worker, %{"due_on" => "2026-11-09"})

      assert_no_email_sent()
      assert Repo.aggregate(Reminder, :count) == 0
    end

    test "sends nothing when a newer due day has come" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      today(~D[2026-11-16])

      assert :ok = perform_job(Worker, %{"due_on" => "2026-11-09"})

      assert_no_email_sent()
      assert Repo.aggregate(Reminder, :count) == 0
    end

    test "a retried cron job keeps the due day it was inserted on after midnight" do
      staff =
        staff_fixture(%{
          first_name: "Ada",
          last_name: "Lovelace",
          email: "ada@example.com",
          not_in_directory: false
        })

      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      # The Monday cron job failed and Oban rescheduled it just after midnight
      # on Tuesday: scheduled_at moved, inserted_at still names Monday.
      inserted_at = DateTime.new!(~D[2026-11-09], ~T[08:00:00], Clock.zone())
      scheduled_at = DateTime.new!(~D[2026-11-10], ~T[00:01:00], Clock.zone())
      today(~D[2026-11-10])

      job =
        build_job(Worker, %{},
          attempt: 2,
          inserted_at: inserted_at,
          scheduled_at: scheduled_at
        )

      assert :ok = perform_job(job)

      assert [reminder] = Reminders.list_reminders(staff)
      assert reminder.sent_on == ~D[2026-11-09]

      assert_email_sent(fn email ->
        assert email.to == [{"Ada Lovelace", "ada@example.com"}]
      end)
    end

    test "makes up a missed run two days after the due day" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      today(~D[2026-11-11])

      assert :ok = perform_job(Worker, %{"due_on" => "2026-11-09"})

      assert [reminder] = Reminders.list_reminders(staff)
      assert reminder.sent_on == ~D[2026-11-09]
    end

    test "logs a missed run more than two days late and stops without another retry" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      today(~D[2026-11-12])

      log =
        capture_log(fn ->
          assert :ok = perform_job(Worker, %{"due_on" => "2026-11-09"})
        end)

      assert log =~ "2026-11-09"
      assert log =~ "not sent"
      assert_no_email_sent()
      assert Repo.aggregate(Reminder, :count) == 0
    end

    test "skips inactive staff, staff not in the Directory, staff with no email and credits" do
      reminder =
        staff_fixture(%{email: "reminder@example.com", not_in_directory: false})

      inactive =
        staff_fixture(%{
          email: "inactive@example.com",
          deactivated_at: DateTime.utc_now(),
          not_in_directory: false
        })

      not_in_directory = staff_fixture(%{email: "new@example.com", not_in_directory: true})
      no_email = staff_fixture(%{email: nil, not_in_directory: false})
      credit = staff_fixture(%{email: "credit@example.com", not_in_directory: false})

      for staff <- [reminder, inactive, not_in_directory, no_email, credit] do
        posted_scan(staff, "20.00")
      end

      {:ok, _payment} =
        Ledger.record_payment(%{
          staff_sid: credit.sid,
          amount: "25.00",
          method: "bank_transfer",
          received_on: ~D[2026-11-02]
        })

      today(~D[2026-11-09])
      assert :ok = run_daily()

      assert_email_sent(fn email ->
        assert email.to == [{"some first_name some last_name", "reminder@example.com"}]
      end)

      assert_no_email_sent()
      assert Reminders.amount_due(credit) == Decimal.new("-5.00")
      assert Reminders.current(credit) == nil
    end

    test "uses the shop's newest collection even when the staff member bought nothing in it" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      other = staff_fixture(%{email: "grace@example.com", not_in_directory: false})

      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})
      posted_scan(other, "5.00", %{collected_on: ~D[2026-11-05]})

      today(~D[2026-11-09])
      assert :ok = run_daily()

      assert_email_sent(fn email ->
        assert email.text_body =~ "Last collection: $0.00"
      end)

      assert Repo.aggregate(Reminder, :count) == 1
    end

    test "ignores a newer scan still in review when choosing the last collection" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "12.40", %{collected_on: ~D[2026-11-01]})
      scan_fixture(%{collected_on: ~D[2026-11-05]})

      today(~D[2026-11-09])
      assert :ok = run_daily()

      assert_email_sent(fn email ->
        assert email.text_body =~ "Last collection: $12.40"
      end)
    end

    test "is firm from the Nth reminder in a row and resets when the staff member pays" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      for date <- [~D[2026-11-02], ~D[2026-11-09], ~D[2026-11-16]] do
        today(date)
        assert :ok = run_daily()
      end

      assert Enum.map(Reminders.list_reminders(staff), & &1.level) == [:firm, :normal, :normal]

      {:ok, _payment} =
        Ledger.record_payment(%{
          staff_sid: staff.sid,
          amount: "20.00",
          method: "bank_transfer",
          received_on: ~D[2026-11-17]
        })

      # A day the schedule does not make due still breaks the run.
      today(~D[2026-11-17])
      assert :ok = run_daily()
      assert Accounts.get_staff!(staff.sid).reminder_streak == 0

      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-20]})
      today(~D[2026-11-23])
      assert :ok = run_daily()

      assert [newest | _older] = Reminders.list_reminders(staff)
      assert newest.level == :normal
      assert Accounts.get_staff!(staff.sid).reminder_streak == 1
    end
  end

  describe "current/1" do
    test "uses the level and text of the latest reminder in the run" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      today(~D[2026-11-09])
      assert %{level: :normal, text: text} = Reminders.current(staff)
      assert text == Settings.get(:reminder_text_normal)
      assert :ok = run_daily()

      assert %{level: :normal} = Reminders.current(Accounts.get_staff!(staff.sid))
    end

    test "gives no banner to a staff member with no email" do
      staff = staff_fixture(%{email: nil, not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      assert Reminders.current(staff) == nil
    end

    test "gives no banner when reminders are disabled" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})
      settings(reminders_enabled: false)

      assert Reminders.current(staff) == nil

      today(~D[2026-11-09])
      assert :ok = run_daily()
      assert_no_email_sent()
    end
  end

  describe "statement/1" do
    test "lists each reminder under the collection after it" do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})

      today(~D[2026-11-09])
      assert :ok = run_daily()

      statement = Reports.statement(staff)
      open = Enum.find(statement.entries, &(&1.collected_on == nil))
      assert [reminder] = open.reminders
      assert reminder.sent_on == ~D[2026-11-09]
      assert reminder.level == :normal
    end
  end

  # The daily cron job has no due day argument; it takes the day it was
  # inserted. A test builds it for the mocked today so the job matches.
  defp run_daily do
    at = DateTime.new!(Clock.today(), ~T[08:00:00], Clock.zone())
    perform_job(build_job(Worker, %{}, inserted_at: at))
  end

  defp today(date) do
    Application.put_env(:chathams, Clock, today: date)
  end

  defp settings(attrs) do
    Settings.ensure_exists!()
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
  end
end
