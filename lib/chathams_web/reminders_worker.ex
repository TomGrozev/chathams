defmodule Chathams.Reminders.Worker do
  @moduledoc """
  The daily reminder run.

  The job runs every day and hands the work to `Chathams.Reminders.send_due/1`,
  with the public address of the staff portal that the email links to. The run
  reads the schedule and the reminder limit from settings on every go. A day the
  schedule does not make due sends nothing, and a day the job runs twice sends
  one reminder per staff member, because the reminder log allows one row per
  staff member per day.

  The module keeps its `Chathams.Reminders` name because Oban stores the
  worker's name in every job, and the crontab and any queued jobs name it that
  way. The file lives in the web tree because it reads the endpoint's public
  URL, and `Chathams.Reminders` must compile without the web layer.
  """

  use Oban.Worker, queue: :reminders, max_attempts: 1

  require Logger

  alias Chathams.Reminders

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    {:ok, %{sent: sent, failed: failed}} = Reminders.send_due(portal_url())

    Logger.info("Reminders sent: #{length(sent)}.")

    Enum.each(failed, fn {staff, reason} ->
      Logger.warning("Reminder to #{staff.sid} failed: #{inspect(reason)}")
    end)

    :ok
  end

  defp portal_url, do: ChathamsWeb.Endpoint.url() <> "/"
end
