defmodule Chathams.Reminders.Worker do
  # A missed or failed run may be made up for at most this many days after its
  # due day. The first attempt runs at 08:00 on the due day, and hourly
  # retries through the end of the second day need 64 attempts in all.
  @makeup_days 2
  @retry_interval 3600
  @max_attempts 64

  @moduledoc """
  The daily reminder run.

  The job hands the work to `Chathams.Reminders.send_due/2`, with the public
  address of the staff portal that the email links to. The run reads the
  schedule and the reminder limit from settings on every go. A day the
  schedule does not make due sends nothing, and a day the job runs twice sends
  one reminder per staff member, because the reminder log allows one row per
  staff member per day.

  A job keeps its own due day: a scheduled job carries it in `due_on`, and the
  daily cron job takes the day it was inserted in the configured time zone, so
  a retry after midnight still runs for the same due day. The run sends only
  when the current schedule still makes that day due and no newer due day has
  come.

  Every run also schedules a job for the next due day at the cron hour, so a
  cron tick missed while the app was down runs late on start. A missed or
  failed run is made up for at most #{@makeup_days} days after its due day;
  after that the run logs what was not sent and ends without another retry. A
  failed delivery returns an error so Oban retries it; the reminder log skips
  the staff already reminded on that day, so a run that failed part way or a
  second overlapping run sends only what is missing.

  The module keeps its `Chathams.Reminders` name because Oban stores the
  worker's name in every job, and the crontab and any queued jobs name it that
  way. The file lives in the web tree because it reads the endpoint's public
  URL, and `Chathams.Reminders` must compile without the web layer.
  """

  use Oban.Worker, queue: :reminders, max_attempts: @max_attempts

  require Logger

  alias Chathams.Clock
  alias Chathams.Reminders
  alias Chathams.Settings

  @impl Oban.Worker
  def perform(%Oban.Job{} = job) do
    today = Clock.today()

    case due_on(job) do
      {:ok, due_on} -> run(due_on, today, Date.diff(today, due_on))
      :error -> drop(job, today)
    end
  end

  # Oban passes the job to backoff/1. One hourly retry fits the make-up
  # window the attempt limit covers.
  @impl Oban.Worker
  def backoff(%Oban.Job{}), do: @retry_interval

  defp run(due_on, today, days_late) when days_late > @makeup_days do
    Logger.warning(
      "Reminders for #{Date.to_iso8601(due_on)} were not sent: the run is " <>
        "#{days_late} days late, past the #{@makeup_days} day make-up limit."
    )

    schedule_next(today)
    :ok
  end

  defp run(due_on, today, _days_late), do: send_due(due_on, today)

  defp send_due(due_on, today) do
    case current_due_day?(due_on, today) do
      true ->
        deliver(due_on, today)

      false ->
        schedule_next(today)
        :ok
    end
  end

  defp deliver(due_on, today) do
    {:ok, %{sent: sent, failed: failed}} = Reminders.send_due(portal_url(), due_on)

    Logger.info("Reminders sent: #{length(sent)}.")

    Enum.each(failed, fn {staff, reason} ->
      Logger.warning("Reminder to #{staff.sid} failed: #{inspect(reason)}")
    end)

    schedule_next(today)

    case failed do
      [] ->
        :ok

      failed ->
        {:error, {:delivery_failed, Enum.map(failed, fn {staff, _reason} -> staff.sid end)}}
    end
  end

  # A scheduled job carries its due day in its arguments. The daily cron job
  # has no arguments, so it takes the day it was inserted: Oban rewrites
  # scheduled_at on every retry, and inserted_at is what keeps the cron job's
  # due day across midnight.
  defp due_on(%Oban.Job{args: %{"due_on" => due_on}}) do
    case Date.from_iso8601(due_on) do
      {:ok, date} -> {:ok, date}
      {:error, _error} -> :error
    end
  end

  defp due_on(%Oban.Job{inserted_at: %DateTime{} = inserted_at}) do
    {:ok, inserted_at |> DateTime.shift_zone!(Clock.zone()) |> DateTime.to_date()}
  end

  # The due day must not be in the future and the schedule must not have
  # reached a newer due day by today. `Chathams.Reminders.send_due/2` itself
  # sends nothing for a day the current schedule no longer makes due, while
  # still dropping the streaks of staff no longer due a reminder.
  defp current_due_day?(due_on, today) do
    settings = Settings.get()

    not Date.after?(due_on, today) and
      Date.after?(Reminders.next_due_date(due_on, settings), today)
  end

  defp drop(job, today) do
    Logger.warning("Reminder job #{job.id} skipped: its due day cannot be read.")
    schedule_next(today)
    :ok
  end

  defp schedule_next(today) do
    next = Reminders.next_due_date(today, Settings.get())

    at =
      DateTime.new!(next, ~T[08:00:00], Clock.zone())
      |> DateTime.shift_zone!("Etc/UTC")

    _ =
      new(%{"due_on" => Date.to_iso8601(next)},
        scheduled_at: at,
        unique: [period: 60, fields: [:worker, :args], timestamp: :scheduled_at]
      )
      |> Oban.insert()

    :ok
  end

  defp portal_url, do: ChathamsWeb.Endpoint.url() <> "/"
end
