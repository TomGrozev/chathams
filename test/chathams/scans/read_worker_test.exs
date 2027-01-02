defmodule Chathams.Scans.ReadWorkerTest do
  # Not async: tests swap the global scan reader result and use the shared DB sandbox.
  use Chathams.DataCase, async: false

  use Oban.Testing, repo: Chathams.Repo

  import Chathams.ScansFixtures

  alias Chathams.Repo
  alias Chathams.Scan.ReaderStub
  alias Chathams.Scans
  alias Chathams.Scans.ReadWorker
  alias Chathams.Storage

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    original = Application.get_env(:chathams, :scan_reader_result)
    on_exit(fn -> restore_result(original) end)
    :ok
  end

  test "moves a scan to in_review and stores its page image, crops and read" do
    scan = upload_fixture()

    assert :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})

    scan = Scans.get_scan_with_pages!(scan.id)
    assert scan.status == "in_review"
    assert scan.page_count == 1

    assert [page] = scan.pages
    assert page.number == 1
    assert page.status == "ok"

    assert {:ok, page_image} = Storage.get(page.image_key)
    assert page_image == ReaderStub.page_read().image

    row = hd(page.read["rows"])
    assert row["sid"] == "ABC1234"
    box = hd(row["boxes"])
    assert box["amount"] == "2.50"
    assert box["crop_key"]

    assert {:ok, crop} = Storage.get(box["crop_key"])
    assert crop == hd(hd(ReaderStub.page_read().rows).boxes).crop
  end

  test "records the reading error and leaves the scan failed" do
    Application.put_env(:chathams, :scan_reader_result, {:error, :unreadable_pdf})
    scan = upload_fixture()

    assert :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})

    scan = Scans.get_scan!(scan.id)
    assert scan.status == "failed"
    assert scan.read_error =~ "unreadable_pdf"
    assert Scans.get_scan_with_pages!(scan.id).pages == []
  end

  test "a reader that raises still records the error on the scan" do
    Application.put_env(
      :chathams,
      :scan_reader_result,
      {:raise, RuntimeError.exception("page render failed")}
    )

    scan = upload_fixture()

    assert :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})

    scan = Scans.get_scan!(scan.id)
    assert scan.status == "failed"
    assert scan.read_error =~ "page render failed"
  end

  test "a repeated job leaves a scan already in review unchanged" do
    scan = upload_fixture()

    assert :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})
    assert :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})

    scan = Scans.get_scan_with_pages!(scan.id)
    assert scan.status == "in_review"
    assert [%{number: 1}] = scan.pages
  end

  test "a repeated reading does not duplicate pages or overwrite in review" do
    scan = upload_fixture()

    assert :ok = Scans.record_reading(scan, [ReaderStub.page_read()])
    assert :ok = Scans.record_reading(scan, [ReaderStub.page_read()])

    scan = Scans.get_scan_with_pages!(scan.id)
    assert scan.status == "in_review"
    assert [%{number: 1}] = scan.pages
  end

  test "Lifeline makes an interrupted read job available again" do
    scan = scan_fixture(%{status: "reading"})
    {:ok, job} = ReadWorker.new(%{"scan_id" => scan.id}) |> Oban.insert()

    job =
      job
      |> Ecto.Changeset.change(
        state: "executing",
        attempt: 1,
        attempted_at: DateTime.add(DateTime.utc_now(), -600, :second)
      )
      |> Repo.update!()

    assert {:ok, [rescued]} =
             Oban.Engine.rescue_jobs(Oban.config(), Oban.Job, rescue_after: 60_000)

    assert rescued == %{id: job.id, queue: "scan_reading", state: "available"}
  end

  test "retry re-enqueues the job and a successful read clears the error" do
    Application.put_env(:chathams, :scan_reader_result, {:error, :unreadable_pdf})
    scan = upload_fixture()
    :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})

    scan = Scans.get_scan!(scan.id)
    assert scan.status == "failed"

    Application.put_env(:chathams, :scan_reader_result, {:ok, [ReaderStub.page_read()]})
    assert {:ok, retried} = Scans.retry_scan(scan)
    assert retried.status == "reading"

    assert :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})

    scan = Scans.get_scan!(scan.id)
    assert scan.status == "in_review"
    assert scan.read_error == nil
  end

  defp restore_result(nil), do: Application.delete_env(:chathams, :scan_reader_result)
  defp restore_result(value), do: Application.put_env(:chathams, :scan_reader_result, value)
end
