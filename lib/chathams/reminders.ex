defmodule Chathams.Reminders do
  @moduledoc """
  Reminders: the email and the portal banner for a staff member whose balance,
  less their pending payment claims, is above the reminder limit.

  The daily job runs every day but sends only on the days the admin schedule
  makes due, and never twice on one due day. Every day's run also drops the
  reminder streak of anyone who is no longer due a reminder, so the firm text
  starts only after a continuous run of reminders.

  The email and the banner read the same level and text, so a staff member
  reads one reminder in both places.
  """

  import Ecto.Query, warn: false

  alias Chathams.Accounts
  alias Chathams.Accounts.Staff
  alias Chathams.Claims
  alias Chathams.Clock
  alias Chathams.Ledger
  alias Chathams.Mailer
  alias Chathams.PostingRules
  alias Chathams.Reminders.Email
  alias Chathams.Reminders.Reminder
  alias Chathams.Repo
  alias Chathams.Settings

  # Weeks in the schedule are counted from this Monday, so the interval stays
  # steady across year ends and a change of interval keeps the same anchor.
  @schedule_anchor ~D[1970-01-05]

  @typedoc """
  What the portal banner shows: the level and text the next reminder would
  use, the balance and the reminder limit.
  """
  @type current :: %{
          level: :normal | :firm,
          text: String.t(),
          balance: Decimal.t(),
          limit: Decimal.t(),
          bank_details: String.t()
        }

  @typedoc "The outcome of one daily run."
  @type run :: %{sent: [Reminder.t()], failed: [{Staff.t(), term()}]}

  @doc """
  Runs today's reminder check and returns what went out.

  See `send_due/2` for the due day and how a repeated run avoids a second
  email.
  """
  @spec send_due(String.t()) :: {:ok, run()}
  def send_due(portal_url) when is_binary(portal_url) do
    send_due(portal_url, Clock.today())
  end

  @doc """
  Runs the reminder check for the due day `due_on` and returns what went out.

  A run first drops the streak of every staff member who is no longer due a
  reminder, then sends on a due day when reminders are enabled. Staff who are
  inactive, not in the Directory, have no email, or are in credit get none.
  A staff member already reminded on `due_on` is skipped, so a run repeated
  after a failed delivery or an overlapping job sends only what is missing.

  `portal_url` is the public address of the staff portal the email links to.
  The caller supplies it so this context never reads the web layer.
  """
  @spec send_due(String.t(), Date.t()) :: {:ok, run()}
  def send_due(portal_url, %Date{} = due_on) when is_binary(portal_url) do
    settings = Settings.get()
    balances = Ledger.balances()
    pending = Claims.pending_totals()
    staff = Accounts.list_staff()

    reset_streaks(staff, balances, pending, settings)

    run =
      if settings.reminders_enabled and due?(due_on, settings),
        do: deliver(staff, balances, pending, settings, due_on, portal_url),
        else: %{sent: [], failed: []}

    {:ok, run}
  end

  @doc """
  Returns the banner content for a staff member, or nil when they get none.

  The banner uses the same test and the same eligibility as the email: the
  balance less pending claims above the reminder limit, with reminders enabled,
  for a staff member who is active, in the Directory and has an email. It uses
  the level of the latest reminder in the run, or the normal level when none has
  gone out yet.
  """
  @spec current(Staff.t()) :: current() | nil
  def current(%Staff{} = staff) do
    settings = Settings.get()
    balance = Ledger.balance(staff)
    pending = pending_total(staff)

    if settings.reminders_enabled and remindable?(staff) and
         above_limit?(staff, balance, pending, settings.reminder_limit) do
      level = level(max(staff.reminder_streak, 1), settings.reminders_before_firm)

      %{
        level: level,
        text: text(settings, level),
        balance: balance,
        limit: settings.reminder_limit,
        bank_details: settings.bank_details
      }
    end
  end

  @doc """
  Returns the amount the reminder test uses: the balance less pending claims.

  A negative amount is a credit, and a staff member in credit gets no
  reminder.
  """
  @spec amount_due(Staff.t() | String.t()) :: Decimal.t()
  def amount_due(staff_or_sid) do
    sid = sid_of(staff_or_sid)
    Decimal.sub(Ledger.balance(sid), pending_total(sid))
  end

  @doc """
  True when a staff member is above the reminder limit.

  The deciding amount is the balance less the pending payment claims, never
  the raw balance. Only an active staff member can be above the limit: a
  deactivated staff member is never reminded, so the Balances report leaves
  their row unmarked and the home count leaves them out, and the number on
  the home page matches the rows it links to. Being in the Directory and
  having an email address decide delivery of a reminder, not this test.
  """
  @spec above_limit?(Staff.t(), Decimal.t(), Decimal.t(), Decimal.t()) :: boolean()
  def above_limit?(
        %Staff{} = staff,
        balance,
        pending_total,
        limit \\ Settings.get(:reminder_limit)
      ) do
    active?(staff) and Decimal.compare(Decimal.sub(balance, pending_total), limit) == :gt
  end

  @doc """
  Lists one staff member's reminders, newest first.
  """
  @spec list_reminders(Staff.t() | String.t()) :: [Reminder.t()]
  def list_reminders(staff_or_sid) do
    sid = sid_of(staff_or_sid)

    Repo.all(
      from(r in Reminder,
        where: r.staff_sid == ^sid,
        order_by: [desc: r.sent_on, desc: r.id]
      )
    )
  end

  @doc """
  True when reminders fall due on `date` for the admin schedule.

  The schedule is every `reminder_interval_weeks` weeks on `reminder_weekday`
  (1 = Monday, 7 = Sunday). An interval of 1 makes every such weekday due.
  """
  @spec due?(Date.t(), Settings.Setting.t()) :: boolean()
  def due?(%Date{} = date, settings \\ Settings.get()) do
    Date.day_of_week(date) == settings.reminder_weekday and
      rem(div(Date.diff(date, @schedule_anchor), 7), settings.reminder_interval_weeks) == 0
  end

  @doc """
  Returns the most recent date on or before `date` that the schedule makes due.

  This is the day a missed run is made up on: only the latest due day is sent,
  so an outage never produces a backlog of old reminders.
  """
  @spec latest_due_date(Date.t(), Settings.Setting.t()) :: Date.t()
  def latest_due_date(%Date{} = date, settings \\ Settings.get()) do
    date
    |> window(-1, 7 * settings.reminder_interval_weeks)
    |> Enum.find(&due?(&1, settings))
  end

  @doc """
  Returns the first date after `date` that the schedule makes due.
  """
  @spec next_due_date(Date.t(), Settings.Setting.t()) :: Date.t()
  def next_due_date(%Date{} = date, settings \\ Settings.get()) do
    date
    |> Date.add(1)
    |> window(1, 7 * settings.reminder_interval_weeks)
    |> Enum.find(&due?(&1, settings))
  end

  # One interval of days either side of the anchor date covers every weekday
  # the schedule can land on.
  defp window(date, step, span), do: Enum.map(0..span, &Date.add(date, &1 * step))

  ## Sending

  defp deliver(staff, balances, pending, settings, today, portal_url) do
    staff
    |> Enum.filter(&remindable?/1)
    |> Enum.reduce(%{sent: [], failed: []}, fn member, acc ->
      balance = Map.get(balances, member.sid, zero())
      pending_total = Map.get(pending, member.sid, zero())
      amount = Decimal.sub(balance, pending_total)

      if above_limit?(member, balance, pending_total, settings.reminder_limit) do
        send_one(member, amount, balance, settings, today, portal_url, acc)
      else
        acc
      end
    end)
  end

  # The reminder row is the claim on the day: the unique index on the staff
  # member and day lets exactly one run record it, so a second overlapping run
  # finds the row taken and sends nothing. The row and the streak bump commit
  # before delivery, and are released again when delivery fails so the next
  # daily run can try.
  defp send_one(staff, amount, balance, settings, today, portal_url, acc) do
    case claim(staff, today, amount, balance, settings) do
      {:ok, {reminder, level}} ->
        case deliver_email(staff, level, balance, settings, portal_url) do
          :ok ->
            %{acc | sent: acc.sent ++ [reminder]}

          {:error, reason} ->
            release(reminder)
            %{acc | failed: acc.failed ++ [{staff, reason}]}
        end

      :already_reminded ->
        acc
    end
  end

  # A raise or exit from the mailer is a failed delivery like any other: the
  # claim must be released so the statement does not log an unsent reminder.
  defp deliver_email(staff, level, balance, settings, portal_url) do
    email =
      Email.reminder(%{
        staff: staff,
        level: level,
        text: text(settings, level),
        balance: balance,
        last_collection_total: last_collection_total(staff),
        claims: Claims.pending_claims(staff),
        bank_details: settings.bank_details,
        portal_url: portal_url
      })

    case Mailer.deliver(email) do
      {:ok, _email} -> :ok
      {:error, reason} -> {:error, reason}
    end
  rescue
    error -> {:error, {:exception, Exception.message(error)}}
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  # The staff row lock makes the streak read and bump one step, so the level
  # follows the reminders that actually went out.
  defp claim(staff, today, amount, balance, settings) do
    Repo.transaction(fn ->
      fresh =
        Repo.one!(from s in Staff, where: s.sid == ^staff.sid, lock: "FOR UPDATE")

      level = level(fresh.reminder_streak + 1, settings.reminders_before_firm)

      reminder =
        %Reminder{}
        |> Reminder.changeset(%{
          staff_sid: fresh.sid,
          sent_on: today,
          sent_at: DateTime.utc_now(),
          balance: balance,
          amount_due: amount,
          level: level
        })
        |> Repo.insert()
        |> case do
          {:ok, reminder} -> reminder
          {:error, changeset} -> taken_or_rollback(changeset)
        end

      from(s in Staff, where: s.sid == ^fresh.sid)
      |> Repo.update_all(inc: [reminder_streak: 1])

      {reminder, level}
    end)
    |> case do
      {:ok, claimed} ->
        {:ok, claimed}

      {:error, :already_reminded} ->
        :already_reminded

      {:error, {:reminder_insert_failed, changeset}} ->
        raise "could not record a reminder: #{inspect(changeset.errors)}"
    end
  end

  # A conflict on the unique index is how a concurrent run loses the race. Any
  # other insert error is a bug and must not read as "already reminded".
  defp taken_or_rollback(%Ecto.Changeset{errors: errors} = changeset) do
    if Keyword.has_key?(errors, :staff_sid) do
      Repo.rollback(:already_reminded)
    else
      Repo.rollback({:reminder_insert_failed, changeset})
    end
  end

  defp release(%Reminder{} = reminder) do
    Repo.transaction(fn ->
      Repo.delete!(reminder)

      from(s in Staff, where: s.sid == ^reminder.staff_sid)
      |> Repo.update_all(inc: [reminder_streak: -1])
    end)

    :ok
  end

  # A staff member who cannot get a reminder breaks the run as surely as one
  # who has paid: the firm text must follow reminders, not a paused count.
  defp reset_streaks(staff, balances, pending, settings) do
    reset =
      staff
      |> Enum.filter(&(&1.reminder_streak > 0))
      |> Enum.reject(fn member ->
        balance = Map.get(balances, member.sid, zero())
        pending_total = Map.get(pending, member.sid, zero())

        remindable?(member) and
          above_limit?(member, balance, pending_total, settings.reminder_limit)
      end)
      |> Enum.map(& &1.sid)

    if reset != [] do
      from(s in Staff, where: s.sid in ^reset)
      |> Repo.update_all(set: [reminder_streak: 0])
    end

    :ok
  end

  ## Reading

  defp pending_total(sid) do
    sid |> Claims.pending_claims() |> Enum.reduce(zero(), &Decimal.add(&1.amount, &2))
  end

  # The newest collection the shop posted, not the newest one this staff member
  # appears in and not a scan still in review: a collection with no purchase by
  # them reads as $0.00 rather than falling back to an older total.
  defp last_collection_total(staff) do
    with %Date{} = date <- newest_posted_collection(),
         %{} = entry <- Enum.find(Ledger.staff_history(staff), &(&1.collected_on == date)) do
      Enum.reduce(entry.purchases, zero(), &Decimal.add(&1.amount, &2))
    else
      _ -> zero()
    end
  end

  defp newest_posted_collection do
    Enum.find_value(Ledger.list_collections(), fn collection ->
      if Enum.any?(collection.scans, &(&1.status in PostingRules.posted_statuses())),
        do: collection.collected_on
    end)
  end

  defp level(streak, before_firm) when streak >= before_firm, do: :firm
  defp level(_streak, _before_firm), do: :normal

  defp text(settings, :firm), do: settings.reminder_text_firm
  defp text(settings, :normal), do: settings.reminder_text_normal

  defp remindable?(%Staff{not_in_directory: false, email: email} = staff),
    do: active?(staff) and is_binary(email) and String.trim(email) != ""

  defp remindable?(_staff), do: false

  defp active?(%Staff{deactivated_at: nil}), do: true
  defp active?(_staff), do: false

  defp sid_of(%Staff{sid: sid}), do: sid
  defp sid_of(sid) when is_binary(sid), do: Staff.normalize_sid(sid)

  defp zero, do: Decimal.new("0.00")
end
