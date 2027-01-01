defmodule Chathams.Reminders.Worker do
  @moduledoc """
  The daily reminder run.

  The job runs every day and hands the work to `Chathams.Reminders.send_due/2`,
  with the public address of the staff portal that the email links to. The run
  reads the schedule and the reminder limit from settings on every go. A day the
  schedule does not make due sends nothing, and a day the job runs twice sends
  one reminder per staff member, because the reminder log allows one row per
  staff member per day.

  Every run also schedules a job for the next due day at the cron hour. If the
  app is down when that day's cron tick would fire, the scheduled job is still
  in the Oban jobs table and runs on the next start, making up the most recent
  due day. A failed delivery returns an error so Oban retries the run; the
  reminder log skips the staff already reminded on that day, so a run that
  failed part way sends only what is missing.

  The module keeps its `Chathams.Reminders` name because Oban stores the
  worker's name in every job, and the crontab and any queued jobs name it that
  way. The file lives in the web tree because it reads the endpoint's public
  URL, and `Chathams.Reminders` must compile without the web layer.
  """

  use Oban.Worker, queue: :reminders, max_attempts: 48

  require Logger

  alias Chathams.Clock
  alias Chathams.Reminders
  alias Chathams.Settings

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    today = Clock.today()
    due_on = due_on(args, today) || today

    {:ok, %{sent: sent, failed: failed}} = Reminders.send_due(portal_url(), due_on)

    Logger.info("Reminders sent: #{length(sent)}.")

    Enum.each(failed, fn {staff, reason} ->
      Logger.warning("Reminder to #{staff.sid} failed: #{inspect(reason)}")
    end)

    schedule_next(today)

    if failed == [] do
      :ok
    else
      {:error, {:delivery_failed, Enum.map(failed, fn {staff, _reason} -> staff.sid end)}}
    end
  end

  # Retry hourly at first and then every six hours, so a relay outage that
  # lasts through a reminder day is still made up before the next due day.
  @impl Oban.Worker
  def backoff(attempt), do: min(attempt * 3600, 21_600)

  # A scheduled job carries its due day, so a make-up run keeps that day as the
  # reminder log key. Only the most recent due day is made up: a newer due day
  # replaces an older missed one instead of sending a backlog.
  defp due_on(%{"due_on" => due_on}, today) do
    with {:ok, date} <- Date.from_iso8601(due_on),
         true <- Date.compare(date, today) != :gt do
      Reminders.latest_due_date(today)
    else
      _ -> nil
    end
  end

  defp due_on(_args, today) do
    if Reminders.due?(today), do: today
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
