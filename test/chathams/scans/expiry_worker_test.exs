defmodule Chathams.Scans.ExpiryWorkerTest do
  # Not async: Oban is in manual mode, the sandbox is shared and the test moves
  # the global clock.
  use Chathams.DataCase, async: false

  use Oban.Testing, repo: Chathams.Repo

  import Chathams.ScansFixtures

  alias Chathams.Clock
  alias Chathams.Repo
  alias Chathams.Scans
  alias Chathams.Scans.{ExpiryWorker, Page, ReadWorker}
  alias Chathams.Settings
  alias Chathams.Storage

  @today ~D[2026-11-04]

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    previous = Application.get_env(:chathams, Clock)

    Application.put_env(:chathams, Clock, today: @today)

    on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:chathams, Clock)
        value -> Application.put_env(:chathams, Clock, value)
      end
    end)

    :ok
  end

  test "deletes the files of a scan posted longer ago than the retention period and marks it expired" do
    scan = posted_scan(~U[2025-11-03 12:00:00Z])
    scan = Scans.get_scan_with_pages!(scan.id)
    page = hd(scan.pages)
    page_image_key = page.image_key
    box_key = crop_key(page, "boxes")
    cell_key = crop_key(page, "cells")

    assert {:ok, _pdf} = Storage.get(Scans.pdf_key(scan))
    assert {:ok, _image} = Storage.get(page_image_key)
    assert {:ok, _box} = Storage.get(box_key)
    assert {:ok, _cell} = Storage.get(cell_key)

    assert :ok = perform_job(ExpiryWorker, %{})

    assert {:error, :not_found} = Storage.get(Scans.pdf_key(scan))
    assert {:error, :not_found} = Storage.get(page_image_key)
    assert {:error, :not_found} = Storage.get(box_key)
    assert {:error, :not_found} = Storage.get(cell_key)

    expired = Scans.get_scan!(scan.id)
    assert expired.status == "expired"
    assert expired.files_expired_at

    # The record and its pages stay; only the files go.
    assert [_page] = Scans.get_scan_with_pages!(scan.id).pages
  end

  test "a scan posted exactly the retention period ago is not expired" do
    scan = posted_scan(~U[2025-11-04 12:00:00Z])

    assert :ok = perform_job(ExpiryWorker, %{})

    kept = Scans.get_scan!(scan.id)
    assert kept.status == "posted"
    assert kept.files_expired_at == nil
    assert {:ok, _pdf} = Storage.get(Scans.pdf_key(scan))
  end

  test "an unposted scan never expires, however old" do
    for status <- ~w(reading in_review failed) do
      scan =
        scan_fixture(%{
          status: status,
          uploaded_at: ~U[2020-01-01 12:00:00Z],
          posted_at: nil,
          read_error: if(status == "failed", do: "Reading failed")
        })

      :ok = Storage.put(Scans.pdf_key(scan), "%PDF unposted")
    end

    assert :ok = perform_job(ExpiryWorker, %{})

    for scan <- Scans.list_scans() do
      assert scan.status in ~w(reading in_review failed)
      assert scan.files_expired_at == nil
      assert {:ok, _pdf} = Storage.get(Scans.pdf_key(scan))
    end
  end

  test "running again is free: an expired scan is not selected or touched" do
    scan = posted_scan(~U[2025-11-03 12:00:00Z])
    assert :ok = perform_job(ExpiryWorker, %{})
    expired = Scans.get_scan!(scan.id)

    assert :ok = perform_job(ExpiryWorker, %{})

    unchanged = Scans.get_scan!(scan.id)
    assert unchanged.status == "expired"
    assert unchanged.files_expired_at == expired.files_expired_at
  end

  test "broadcasts the scan change so an open page refreshes" do
    scan = posted_scan(~U[2025-11-03 12:00:00Z])
    Scans.subscribe()
    flush_messages()

    assert :ok = perform_job(ExpiryWorker, %{})

    assert_receive {:scan_changed, scan_id}
    assert scan_id == scan.id
  end

  test "reads the retention period from settings on every run, with no restart" do
    Settings.ensure_exists!()
    Settings.get() |> Ecto.Changeset.change(scan_retention_days: 10) |> Repo.update!()

    kept = posted_scan(~U[2026-10-26 12:00:00Z])
    old = posted_scan(~U[2026-10-24 12:00:00Z])

    assert :ok = perform_job(ExpiryWorker, %{})

    assert Scans.get_scan!(kept.id).status == "posted"
    assert Scans.get_scan!(old.id).status == "expired"

    Settings.get() |> Ecto.Changeset.change(scan_retention_days: 1) |> Repo.update!()

    assert :ok = perform_job(ExpiryWorker, %{})

    assert Scans.get_scan!(kept.id).status == "expired"
  end

  test "a failure on one scan does not stop the others and is reported" do
    broken =
      scan_fixture(%{
        status: "posted",
        posted_at: ~U[2025-11-03 12:00:00Z]
      })

    Repo.insert!(%Page{
      scan_id: broken.id,
      number: 1,
      status: "ok",
      image_key: "../not-a-safe-key",
      read: %{}
    })

    healthy = posted_scan(~U[2025-11-03 12:00:00Z])

    result = Scans.expire_files(@today)

    assert Enum.map(result.expired, & &1.id) == [healthy.id]
    assert Enum.map(result.failed, fn {scan, _reason} -> scan.id end) == [broken.id]
    assert Scans.get_scan!(broken.id).status == "posted"
    assert Scans.get_scan!(healthy.id).status == "expired"
  end

  defp posted_scan(posted_at) do
    scan = upload_fixture()
    assert :ok = perform_job(ReadWorker, %{"scan_id" => scan.id})

    scan
    |> Ecto.Changeset.change(status: "posted", posted_at: posted_at)
    |> Repo.update!()
  end

  defp crop_key(page, group) do
    page.read["rows"]
    |> hd()
    |> Map.fetch!(group)
    |> hd()
    |> Map.fetch!("crop_key")
  end

  defp flush_messages do
    receive do
      _message -> flush_messages()
    after
      0 -> :ok
    end
  end
end
