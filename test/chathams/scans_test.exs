defmodule Chathams.ScansTest do
  # Not async: Oban in manual mode and the shared DB sandbox are process-global.
  use Chathams.DataCase, async: false

  use Oban.Testing, repo: Chathams.Repo

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    :ok
  end

  import Chathams.AccountsFixtures
  import Chathams.ScansFixtures

  alias Chathams.Ledger
  alias Chathams.Repo
  alias Chathams.Scan.ReaderStub
  alias Chathams.Scans
  alias Chathams.Scans.{Page, ReadWorker, Scan}
  alias Chathams.Storage
  alias Ecto.Adapters.SQL.Sandbox

  describe "upload_scan/3" do
    test "stores the PDF, creates the scan in reading and enqueues the job" do
      pdf = "%PDF-1.4 upload test"

      assert {:ok, %Scan{} = scan} =
               Scans.upload_scan(
                 %{collected_on: ~D[2026-11-02], original_file_name: "week-1.pdf"},
                 pdf
               )

      assert scan.status == "reading"
      assert scan.collected_on == ~D[2026-11-02]
      assert scan.original_file_name == "week-1.pdf"
      assert scan.file_sha256 == :crypto.hash(:sha256, pdf) |> Base.encode16(case: :lower)
      assert scan.uploaded_at

      assert {:ok, ^pdf} = Storage.get(Scans.pdf_key(scan))
      assert_enqueued(worker: ReadWorker, args: %{scan_id: scan.id})
    end

    test "blocks an identical file and returns the existing scan" do
      pdf = "%PDF-1.4 duplicate test"

      assert {:ok, first} =
               Scans.upload_scan(
                 %{collected_on: ~D[2026-11-02], original_file_name: "first.pdf"},
                 pdf
               )

      assert {:error, {:duplicate, existing}} =
               Scans.upload_scan(
                 %{collected_on: ~D[2026-11-03], original_file_name: "second.pdf"},
                 pdf
               )

      assert existing.id == first.id
      assert Repo.aggregate(Scan, :count) == 1
    end

    test "warns when the collection date is earlier than the latest posted collection" do
      scan_fixture(%{
        status: "posted",
        collected_on: ~D[2026-11-01],
        posted_at: DateTime.utc_now()
      })

      {:ok, older} =
        Scans.upload_scan(
          %{collected_on: ~D[2026-10-15], original_file_name: "older.pdf"},
          "%PDF older"
        )

      assert Scans.collection_warning(older) =~ "earlier than the latest posted collection"
      assert Scans.collection_warning(older) =~ "2026-11-01"

      {:ok, newer} =
        Scans.upload_scan(
          %{collected_on: ~D[2026-11-05], original_file_name: "newer.pdf"},
          "%PDF newer"
        )

      refute Scans.collection_warning(newer)
    end
  end

  describe "delete_scan/2" do
    test "deletes an unposted scan with its records and files" do
      scan = upload_fixture()
      :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})

      scan = Scans.get_scan_with_pages!(scan.id)
      assert [page] = scan.pages
      image_key = page.image_key

      crop_key =
        page.read["rows"] |> hd() |> Map.fetch!("boxes") |> hd() |> Map.fetch!("crop_key")

      assert {:ok, _scan} = Storage.get(Scans.pdf_key(scan))
      assert {:ok, _image} = Storage.get(image_key)
      assert {:ok, _crop} = Storage.get(crop_key)

      assert {:ok, _deleted} = Scans.delete_scan(scan)

      assert Scans.get_scan(scan.id) == nil
      assert Repo.aggregate(Page, :count) == 0
      assert {:error, :not_found} = Storage.get(Scans.pdf_key(scan))
      assert {:error, :not_found} = Storage.get(image_key)
      assert {:error, :not_found} = Storage.get(crop_key)
    end

    test "refuses to delete a posted scan" do
      scan = scan_fixture(%{status: "posted", posted_at: DateTime.utc_now()})

      assert {:error, :posted} = Scans.delete_scan(scan)
      assert Scans.get_scan(scan.id)
    end

    test "refuses to delete a scan posted while deletion runs" do
      parent = self()

      {scan_id, staff_sid} =
        unboxed_run(fn ->
          staff = staff_fixture(%{sid: "ABC1234"})
          scan = scan_fixture(%{status: "reading", collected_on: ~D[2026-11-01]})
          :ok = Scans.record_reading(scan, [ReaderStub.page_read()])
          scan = Scans.get_scan_with_pages!(scan.id)
          {:ok, ingested} = Ledger.ingest_scan(scan)
          {ingested.id, staff.sid}
        end)

      on_exit(fn -> cleanup_scan_and_staff(scan_id, staff_sid) end)
      stale = unboxed_run(fn -> Repo.get!(Scan, scan_id) end)

      poster =
        Task.async(fn ->
          unboxed_run(fn ->
            Repo.transaction(fn ->
              Repo.one!(from s in Scan, where: s.id == ^scan_id, lock: "FOR UPDATE")
              send(parent, :scan_locked)

              receive do
                :post -> :ok
              after
                10_000 -> raise "poster was not released"
              end

              {:ok, posted} = Ledger.post_scan(Repo.get!(Scan, scan_id))
              send(parent, :posted)

              receive do
                :commit -> :ok
              after
                10_000 -> raise "poster was not committed"
              end

              posted
            end)
          end)
        end)

      assert_receive :scan_locked, 10_000
      send(poster.pid, :post)
      assert_receive :posted, 10_000

      deleter =
        Task.async(fn ->
          unboxed_run(fn ->
            send(parent, :deleting)
            Scans.delete_scan(stale)
          end)
        end)

      assert_receive :deleting, 10_000
      send(poster.pid, :commit)
      assert {:ok, %Scan{status: "posted"}} = Task.await(poster, 15_000)
      assert {:error, :posted} = Task.await(deleter, 15_000)
      assert unboxed_run(fn -> Repo.get(Scan, scan_id) end)
    end
  end

  describe "record_reading/2" do
    test "a late attempt against a posted scan keeps its images and status" do
      scan = scan_fixture(%{status: "reading"})
      :ok = Scans.record_reading(scan, [ReaderStub.page_read()])
      scan = Scans.get_scan_with_pages!(scan.id)
      assert [page] = scan.pages
      crop_key = crop_key(page)

      scan
      |> Ecto.Changeset.change(
        status: "posted",
        posted_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      assert :ok = Scans.record_reading(%{scan | status: "reading"}, [ReaderStub.page_read()])

      assert Scans.get_scan!(scan.id).status == "posted"
      assert {:ok, _image} = Storage.get(page.image_key)
      assert {:ok, _crop} = Storage.get(crop_key)
    end

    test "a late attempt does not give an expired scan files back" do
      scan = scan_fixture(%{status: "reading"})
      :ok = Scans.record_reading(scan, [ReaderStub.page_read()])
      scan = Scans.get_scan_with_pages!(scan.id)
      assert [page] = scan.pages
      crop_key = crop_key(page)
      :ok = Storage.delete_many([page.image_key, crop_key])

      scan
      |> Ecto.Changeset.change(
        status: "expired",
        files_expired_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      assert :ok = Scans.record_reading(%{scan | status: "reading"}, [ReaderStub.page_read()])

      assert Scans.get_scan!(scan.id).status == "expired"
      assert {:error, :not_found} = Storage.get(page.image_key)
      assert {:error, :not_found} = Storage.get(crop_key)
    end

    test "a late failure leaves an in-review or posted scan unchanged" do
      review = scan_fixture(%{status: "in_review", read_error: nil})
      assert :ok = Scans.record_reading_failure(review, :boom)
      assert Scans.get_scan!(review.id).status == "in_review"
      assert Scans.get_scan!(review.id).read_error == nil

      posted = scan_fixture(%{status: "posted", posted_at: DateTime.utc_now(), read_error: nil})
      assert :ok = Scans.record_reading_failure(posted, :boom)
      assert Scans.get_scan!(posted.id).status == "posted"
      assert Scans.get_scan!(posted.id).read_error == nil
    end
  end

  describe "retry_scan/1" do
    test "moves a failed scan back to reading and enqueues the job" do
      scan = scan_fixture(%{status: "failed", read_error: "Reading failed"})

      assert {:ok, retried} = Scans.retry_scan(scan)
      assert retried.status == "reading"
      assert retried.read_error == nil
      assert_enqueued(worker: ReadWorker, args: %{scan_id: scan.id})
    end

    test "refuses a scan that did not fail" do
      scan = scan_fixture(%{status: "in_review"})
      assert {:error, :not_failed} = Scans.retry_scan(scan)
    end

    test "allows retrying a reading scan whose job is no longer live" do
      scan = scan_fixture(%{status: "reading"})
      {:ok, job} = ReadWorker.new(%{"scan_id" => scan.id}) |> Oban.insert()
      job |> Ecto.Changeset.change(state: "discarded") |> Repo.update!()

      assert {:ok, retried} = Scans.retry_scan(scan)
      assert retried.status == "reading"
      assert_enqueued(worker: ReadWorker, args: %{scan_id: scan.id})
    end

    test "refuses to retry a reading scan whose job is still live" do
      scan = scan_fixture(%{status: "reading"})
      {:ok, _job} = ReadWorker.new(%{"scan_id" => scan.id}) |> Oban.insert()

      assert {:error, :still_reading} = Scans.retry_scan(scan)
    end

    test "two retries of one failed scan enqueue a single job" do
      scan = scan_fixture(%{status: "failed", read_error: "Reading failed"})

      assert {:ok, _} = Scans.retry_scan(scan)
      assert {:error, :still_reading} = Scans.retry_scan(scan)

      assert length(all_enqueued(worker: ReadWorker)) == 1
      assert Scans.get_scan!(scan.id).status == "reading"
    end

    test "a stale failed struct cannot retry a scan that moved to review" do
      scan = scan_fixture(%{status: "failed", read_error: "Reading failed"})

      scan
      |> Ecto.Changeset.change(status: "in_review", read_error: nil)
      |> Repo.update!()

      assert {:error, :not_failed} = Scans.retry_scan(scan)
      assert Scans.get_scan!(scan.id).status == "in_review"
      refute_enqueued(worker: ReadWorker, args: %{scan_id: scan.id})
    end
  end

  test "the reader stub is the configured seam" do
    assert Chathams.Scan.ReaderStub == Application.get_env(:chathams, :scan_reader)
    assert {:ok, [page]} = ReaderStub.read("%PDF", Chathams.Sheet.Template)
    assert page.number == 1
  end

  defp unboxed_run(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp cleanup_scan_and_staff(scan_id, staff_sid) do
    unboxed_run(fn ->
      rows =
        "select r.id from scan_rows r join scan_pages p on p.id = r.page_id where p.scan_id = $1"

      Repo.query!(
        "delete from blank_audit_logs where params->>'scan_id' = $1 or params->>'page_id' in (select id::text from scan_pages where scan_id = $2)",
        [Integer.to_string(scan_id), scan_id]
      )

      Repo.query!("delete from payments where row_id in (#{rows})", [scan_id])
      Repo.query!("delete from purchases where row_id in (#{rows})", [scan_id])
      Repo.query!("delete from cash_paid_box_reads where row_id in (#{rows})", [scan_id])

      Repo.query!(
        "delete from duplicate_flags where page_id in (select id from scan_pages where scan_id = $1) or matching_page_id in (select id from scan_pages where scan_id = $1)",
        [scan_id]
      )

      Repo.query!(
        "delete from scan_rows where page_id in (select id from scan_pages where scan_id = $1)",
        [scan_id]
      )

      Repo.query!("delete from scan_pages where scan_id = $1", [scan_id])
      Repo.query!("delete from scans where id = $1", [scan_id])
      Repo.query!("delete from staff where sid = $1", [staff_sid])
    end)
  end

  defp crop_key(page) do
    page.read["rows"] |> hd() |> Map.fetch!("boxes") |> hd() |> Map.fetch!("crop_key")
  end
end
