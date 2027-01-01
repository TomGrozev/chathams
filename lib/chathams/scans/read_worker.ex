defmodule Chathams.Scans.ReadWorker do
  @moduledoc """
  Reads one uploaded scan PDF in the background.

  The job is per scan, on the `scan_reading` queue. Reading never runs in a
  request. A failure records the error on the scan and leaves it `failed` so an
  admin can retry or delete it; the job returns `:ok` so Oban does not retry
  behind the admin's back.

  The few attempts let Oban Lifeline make a job available again when the node
  is killed or redeployed while it is executing. Repeating the job is safe: it
  does nothing unless the scan is still `reading`, and the pages and status
  change in one transaction. When the last attempt is interrupted the job is
  discarded and an admin can retry the still `reading` scan because no reading
  job is live.

  The reader module is configurable (`config :chathams, :scan_reader`) so a
  test can stub the PDF reader without touching the reader itself.
  """

  @max_attempts 3

  use Oban.Worker, queue: :scan_reading, max_attempts: @max_attempts

  alias Chathams.Scan.Reader
  alias Chathams.Scans
  alias Chathams.Scans.Scan
  alias Chathams.Storage

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"scan_id" => scan_id}}) do
    case Scans.get_scan(scan_id) do
      %Scan{status: "reading"} = scan -> read(scan)
      %Scan{} -> :ok
      nil -> :ok
    end
  end

  defp read(scan) do
    with {:ok, pdf} <- Storage.get(Scans.pdf_key(scan)),
         {:ok, pages} <- read_pages(pdf) do
      Scans.record_reading(scan, pages)
    else
      {:error, reason} -> Scans.record_reading_failure(scan, reason)
    end
  end

  # The reader is CPU code over Nx and Evision. A raise there must still leave
  # the scan with a visible error, or the progress bar spins forever.
  defp read_pages(pdf) do
    reader().read(pdf, Chathams.Sheet.Template)
  rescue
    exception -> {:error, Exception.message(exception)}
  end

  defp reader, do: Application.get_env(:chathams, :scan_reader, Reader)
end
