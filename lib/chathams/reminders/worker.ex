defmodule Chathams.Reminders.Worker do
  @moduledoc """
  The daily reminder run.

  The job runs every day and hands the work to `Chathams.Reminders.send_due/0`,
  which reads the schedule and the reminder limit from settings on every run.
  A day the schedule does not make due sends nothing, and a day the job runs
  twice sends one reminder per staff member, because the reminder log allows
  one row per staff member per day.
  """

  use Oban.Worker, queue: :reminders, max_attempts: 1

  require Logger

  alias Chathams.Reminders

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    {:ok, %{sent: sent, failed: failed}} = Reminders.send_due()

    Logger.info("Reminders sent: #{length(sent)}.")

    Enum.each(failed, fn {staff, reason} ->
      Logger.warning("Reminder to #{staff.sid} failed: #{inspect(reason)}")
    end)

    :ok
  end
end
