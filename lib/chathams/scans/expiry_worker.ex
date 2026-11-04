defmodule Chathams.Scans.ExpiryWorker do
  @moduledoc """
  Deletes the files of scans that have outlived the retention period.

  The job runs once a day on the `scan_expiry` queue and hands the work to
  `Chathams.Scans.expire_files/1`, which reads the retention period from
  settings on every run. A scan whose files cannot be deleted stays `posted`
  and is reported in the log, so the other scans still expire and the next
  daily run tries it again.
  """

  use Oban.Worker, queue: :scan_expiry, max_attempts: 1

  require Logger

  alias Chathams.Scans

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    %{expired: expired, failed: failed} = Scans.expire_files()

    Logger.info("Scan expiry removed the files of #{length(expired)} scan(s).")

    Enum.each(failed, fn {scan, reason} ->
      Logger.warning("Scan expiry could not delete scan #{scan.id}: #{inspect(reason)}")
    end)

    :ok
  end
end
