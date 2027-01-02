defmodule Chathams.Scans do
  @moduledoc """
  The Scans context: upload, background reading, retry and deletion.

  An upload hashes the PDF, blocks an identical file with a link to the scan
  that already holds it, stores the file through `Chathams.Storage` and creates
  the scan in `reading`. `Chathams.Scans.ReadWorker` then reads it in the
  background and moves it to `in_review`.

  A scan that is not posted can be deleted with its records and files. A posted
  scan cannot: it expires instead, and its records stay.
  """

  import Ecto.Query, warn: false

  alias Blank.Audit.AuditLog
  alias Chathams.Clock
  alias Chathams.Ledger
  alias Chathams.PostingRules
  alias Chathams.Repo
  alias Chathams.Scan.{BoxRead, CellRead, PageRead, RowRead}
  alias Chathams.Scans.{Page, Scan}
  alias Chathams.Scans.ReadWorker
  alias Chathams.Settings
  alias Chathams.Storage

  @topic "scans"
  @posted_statuses PostingRules.posted_statuses()
  @active_read_job_states ~w(available scheduled executing retryable)

  @doc """
  Subscribes the caller to scan changes, so a page can re-read the list when a
  background read finishes or an admin deletes a scan.
  """
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe do
    Phoenix.PubSub.subscribe(Chathams.PubSub, @topic)
  end

  @doc """
  Returns every scan, newest upload first.
  """
  @spec list_scans() :: [Scan.t()]
  def list_scans do
    Repo.all(from s in Scan, order_by: [desc: s.uploaded_at, desc: s.id])
  end

  @doc """
  Counts the scans waiting in review.
  """
  @spec count_in_review() :: non_neg_integer()
  def count_in_review do
    Repo.aggregate(from(s in Scan, where: s.status == "in_review"), :count)
  end

  @doc """
  Gets one scan, or nil.
  """
  @spec get_scan(integer()) :: Scan.t() | nil
  def get_scan(id) when is_integer(id), do: Repo.get(Scan, id)

  @doc """
  Gets one scan, raising when it does not exist.
  """
  @spec get_scan!(integer()) :: Scan.t()
  def get_scan!(id) when is_integer(id), do: Repo.get!(Scan, id)

  @doc """
  Gets one page with its scan, so a review card can name the page and the file
  it comes from.
  """
  @spec get_page_with_scan!(integer()) :: Page.t()
  def get_page_with_scan!(id) when is_integer(id) do
    Repo.get!(Page, id) |> Repo.preload(:scan)
  end

  @doc """
  Gets one scan with its pages in page order.
  """
  @spec get_scan_with_pages!(integer()) :: Scan.t()
  def get_scan_with_pages!(id) when is_integer(id) do
    Repo.get!(Scan, id) |> Repo.preload(pages: from(p in Page, order_by: p.number))
  end

  @doc """
  Gets one scan with the admins who uploaded and posted it, for the review
  screen.
  """
  @spec get_scan_for_review!(integer()) :: Scan.t()
  def get_scan_for_review!(id) when is_integer(id) do
    Repo.get!(Scan, id) |> Repo.preload([:uploaded_by, :posted_by])
  end

  @doc """
  Uploads one scan PDF.

  `attrs` holds `collected_on` and `original_file_name`. The file is hashed
  first: an identical hash returns `{:error, {:duplicate, scan}}` with the scan
  that already holds it. Otherwise the scan is created in `reading`, the PDF is
  stored, and a reading job is enqueued.
  """
  @spec upload_scan(map(), binary(), AuditLog.t()) ::
          {:ok, Scan.t()} | {:error, {:duplicate, Scan.t()} | Ecto.Changeset.t()}
  def upload_scan(attrs, pdf, audit_context \\ AuditLog.system()) when is_binary(pdf) do
    attrs = stringify_keys(attrs)
    hash = sha256(pdf)

    changeset =
      %Scan{}
      |> Scan.changeset(attrs)
      |> Ecto.Changeset.put_change(:file_sha256, hash)
      |> Ecto.Changeset.put_change(:status, "reading")
      |> Ecto.Changeset.put_change(:uploaded_at, now())
      |> Ecto.Changeset.put_change(:uploaded_by_id, actor_id(audit_context))

    case Repo.insert(changeset) do
      {:ok, scan} -> store_and_enqueue(scan, pdf)
      {:error, changeset} -> duplicate_or_error(hash, changeset)
    end
  end

  @doc """
  Returns the latest collection date among scans that have been posted.

  Expired scans were posted before their files went, so they count too.
  """
  @spec latest_posted_collection_on() :: Date.t() | nil
  def latest_posted_collection_on do
    Repo.one(
      from s in Scan,
        where: s.status in ^@posted_statuses,
        select: max(s.collected_on)
    )
  end

  @doc """
  Returns the warning to show when a scan's collection date is earlier than
  the latest posted collection, or nil when the date is not out of order.
  """
  @spec collection_warning(Scan.t()) :: String.t() | nil
  def collection_warning(%Scan{collected_on: collected_on}) do
    case latest_posted_collection_on() do
      nil ->
        nil

      latest ->
        if Date.before?(collected_on, latest) do
          "The collection date is earlier than the latest posted collection (#{latest})."
        end
    end
  end

  @doc """
  Enqueues reading again for a scan whose reading failed, or for a scan still
  `reading` whose job is no longer live.

  The decision uses the scan's current row under a lock, so a stale struct
  from a second click or an older page cannot queue a second job or move a
  scan that has already moved on.
  """
  @spec retry_scan(Scan.t()) ::
          {:ok, Scan.t()} | {:error, :not_failed | :not_found | :still_reading | term()}
  def retry_scan(%Scan{id: id}) do
    result =
      Repo.transaction(fn ->
        case lock_scan(id) do
          nil -> {:error, :not_found}
          locked -> retry_locked(locked)
        end
      end)

    case result do
      {:ok, {:ok, scan}} ->
        broadcast_change(scan)
        {:ok, scan}

      {:ok, {:error, reason}} ->
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp retry_locked(%Scan{status: "failed"} = scan), do: requeue_locked(scan)

  defp retry_locked(%Scan{status: "reading"} = scan) do
    if active_read_job?(scan),
      do: {:error, :still_reading},
      else: requeue_locked(scan)
  end

  defp retry_locked(%Scan{}), do: {:error, :not_failed}

  defp requeue_locked(scan) do
    scan = scan |> Ecto.Changeset.change(status: "reading", read_error: nil) |> Repo.update!()

    case enqueue(scan) do
      {:ok, _job} ->
        {:ok, scan}

      {:error, reason} ->
        failed =
          scan
          |> Ecto.Changeset.change(
            status: "failed",
            read_error: "Could not start reading: #{inspect(reason)}"
          )
          |> Repo.update!()

        {:ok, failed}
    end
  end

  @doc """
  Returns the IDs of scans with a live reading job, so the scan page can tell
  a scan whose job was lost from one still being read.
  """
  @spec reading_scan_ids() :: MapSet.t()
  def reading_scan_ids do
    from(j in Oban.Job,
      where:
        j.worker == ^Oban.Worker.to_string(ReadWorker) and
          j.state in ^@active_read_job_states,
      select: fragment("(?->>'scan_id')::bigint", j.args)
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp active_read_job?(%Scan{id: id}) do
    Repo.exists?(
      from j in Oban.Job,
        where:
          j.worker == ^Oban.Worker.to_string(ReadWorker) and
            j.state in ^@active_read_job_states and
            fragment("?->>'scan_id' = ?", j.args, ^Integer.to_string(id))
    )
  end

  @doc """
  Deletes an unposted scan with its pages and files.

  A posted or expired scan returns `{:error, :posted}` and is left untouched.
  """
  @spec delete_scan(Scan.t()) :: {:ok, Scan.t()} | {:error, :posted | term()}
  def delete_scan(%Scan{id: id}) do
    result =
      Repo.transaction(fn ->
        case lock_scan(id) do
          nil -> {:error, :not_found}
          locked -> delete_locked(locked)
        end
      end)

    case result do
      {:ok, {:ok, scan}} ->
        broadcast_change(scan)
        {:ok, scan}

      {:ok, {:error, reason}} ->
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp delete_locked(locked) do
    locked = Repo.preload(locked, pages: from(p in Page, order_by: p.number))

    if Scan.unposted?(locked),
      do: delete_files(locked),
      else: {:error, :posted}
  end

  defp delete_files(locked) do
    case Storage.delete_many(files(locked)) do
      :ok ->
        {:ok, _deleted} = Repo.delete(locked)
        {:ok, locked}

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  @doc """
  Deletes the stored files of every posted scan older than the retention
  period and marks each one `expired`.

  The retention period is read from settings on every call. Only scans in
  `posted` are selected, so an unposted scan never expires, an already expired
  scan is left alone, and a repeat run costs nothing. When one scan's files
  cannot be deleted, it stays `posted` and is listed in `:failed`; the run
  carries on with the rest.

  Returns the scans that expired and the ones that failed with their reason.
  """
  @spec expire_files(Date.t()) :: %{expired: [Scan.t()], failed: [{Scan.t(), term()}]}
  def expire_files(today \\ Clock.today()) do
    cutoff = Date.add(today, -Settings.get(:scan_retention_days))

    from(s in Scan,
      where: s.status == "posted",
      where: not is_nil(s.posted_at),
      where:
        fragment(
          "((? AT TIME ZONE 'UTC') AT TIME ZONE ?)::date < ?",
          s.posted_at,
          ^Clock.zone(),
          ^cutoff
        )
    )
    |> Repo.all()
    |> Enum.reduce(%{expired: [], failed: []}, &collect_expiry/2)
  end

  defp collect_expiry(scan, result) do
    case expire_scan(scan) do
      {:ok, expired} -> %{result | expired: [expired | result.expired]}
      {:error, reason} -> %{result | failed: [{scan, reason} | result.failed]}
      :skipped -> result
    end
  end

  defp expire_scan(scan) do
    result =
      Repo.transaction(fn ->
        case lock_scan(scan.id) do
          %Scan{status: "posted"} = locked -> expire_locked(locked)
          _ -> :skipped
        end
      end)

    case result do
      {:ok, {:expired, expired}} ->
        broadcast_change(expired)
        {:ok, expired}

      {:ok, :skipped} ->
        :skipped

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp expire_locked(locked) do
    locked = Repo.preload(locked, :pages)

    case Storage.delete_many(files(locked)) do
      :ok ->
        expired =
          locked
          |> Ecto.Changeset.change(status: "expired", files_expired_at: now())
          |> Repo.update!()

        {:expired, expired}

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  @doc """
  Returns the storage key of a scan's PDF.
  """
  @spec pdf_key(Scan.t()) :: String.t()
  def pdf_key(%Scan{id: id}), do: "scans/#{id}/scan.pdf"

  @doc """
  Returns the storage key of one page image.
  """
  @spec page_image_key(Scan.t(), pos_integer()) :: String.t()
  def page_image_key(%Scan{id: id}, number), do: "scans/#{id}/pages/#{number}.png"

  @doc """
  Reads the stored image of one price box: that box only, never the page
  around it, so it shows no one else's row.

  Returns `{:error, :not_found}` when the box had no crop or the scan's files
  have expired.
  """
  @spec price_box_crop(Scan.t(), pos_integer(), pos_integer(), pos_integer()) ::
          {:ok, binary()} | {:error, term()}
  def price_box_crop(%Scan{} = scan, page_number, row_number, box_number) do
    box_crop(scan, page_number, row_number, :price_box, box_number)
  end

  @doc """
  Reads the stored image of one price or cash paid box.

  This is the one crop lookup for the portal and the review screen.
  """
  @spec box_crop(
          Scan.t(),
          pos_integer(),
          pos_integer(),
          :price_box | :cash_paid_box,
          pos_integer()
        ) :: {:ok, binary()} | {:error, term()}
  def box_crop(%Scan{} = scan, page_number, row_number, kind, box_number) do
    Storage.get(box_key(scan, page_number, row_number, kind, box_number))
  end

  @doc false
  @spec record_reading(Scan.t(), [PageRead.t()]) :: :ok
  def record_reading(%Scan{} = scan, pages) do
    case write_files(scan, pages) do
      {:ok, keys} ->
        store_reading(scan, pages, keys)

      {:error, reason, keys} ->
        fail_reading(scan, "Could not store the scan files: #{inspect(reason)}", keys)
        :ok
    end
  end

  @doc false
  @spec record_reading_failure(Scan.t(), term()) :: :ok
  def record_reading_failure(%Scan{} = scan, reason) do
    fail_reading(scan, reading_error(reason), [])
    :ok
  end

  # Every attempt of a scan writes the same keys, so a late attempt must not
  # delete the keys of a scan that still needs them (in review or posted), and
  # must delete the keys it wrote for an expired, failed or deleted scan so
  # those do not regain files. The row lock makes that decision against the
  # current status.
  defp store_reading(scan, pages, keys) do
    # Directory lookups can be slow; resolve them before the transaction takes
    # the scan lock, so the 15 s database deadline covers only database work.
    directory =
      pages
      |> Enum.map(&page_read_map(scan, &1))
      |> Ledger.directory_lookups()

    result =
      Repo.transaction(fn ->
        case lock_scan(scan.id) do
          nil ->
            Storage.delete_many(keys)
            :deleted

          %Scan{status: "reading"} = locked ->
            store_pages(locked, pages, directory)

          %Scan{status: status} when status in ["in_review", "posted"] ->
            {:skipped, status}

          %Scan{status: status} ->
            Storage.delete_many(keys)
            {:skipped, status}
        end
      end)

    case result do
      {:ok, {:stored, stored}} ->
        broadcast_change(stored)
        :ok

      {:ok, _skipped} ->
        :ok

      {:error, reason} ->
        fail_reading(scan, "Could not store the reading: #{inspect(reason)}", keys)
        :ok
    end
  end

  defp broadcast_change(%Scan{id: id}) do
    Phoenix.PubSub.broadcast(Chathams.PubSub, @topic, {:scan_changed, id})
  end

  defp store_and_enqueue(scan, pdf) do
    case Storage.put(pdf_key(scan), pdf) do
      :ok ->
        start_reading(scan)

      {:error, reason} ->
        Repo.delete!(scan)
        {:error, {:storage, reason}}
    end
  end

  # A start failure is not an upload failure: the scan stays and is marked
  # failed, so the admin can retry it from the scan page.
  defp start_reading(scan) do
    case enqueue(scan) do
      {:ok, _job} ->
        broadcast_change(scan)
        {:ok, scan}

      {:error, reason} ->
        failed = fail_reading(scan, "Could not start reading: #{inspect(reason)}", [])
        {:ok, failed || scan}
    end
  end

  defp duplicate_or_error(hash, changeset) do
    case Repo.get_by(Scan, file_sha256: hash) do
      nil -> {:error, changeset}
      scan -> {:error, {:duplicate, scan}}
    end
  end

  defp enqueue(scan) do
    %{"scan_id" => scan.id}
    |> ReadWorker.new()
    |> Oban.insert()
  end

  defp lock_scan(id) do
    Repo.one(from s in Scan, where: s.id == ^id, lock: "FOR UPDATE")
  end

  # Only a scan still reading may become failed; a late attempt must not
  # overwrite a newer status. Keys written by this attempt are dropped under
  # the same lock except when the scan still needs its files. Returns the
  # failed scan, or nil when the scan was gone or had moved on.
  defp fail_reading(%Scan{id: id}, message, keys) do
    result =
      Repo.transaction(fn ->
        case lock_scan(id) do
          nil ->
            Storage.delete_many(keys)
            nil

          %Scan{status: "reading"} = locked ->
            Storage.delete_many(keys)

            locked
            |> Ecto.Changeset.change(status: "failed", read_error: message)
            |> Repo.update!()

          %Scan{status: status} when status in ["in_review", "posted"] ->
            nil

          %Scan{} ->
            Storage.delete_many(keys)
            nil
        end
      end)

    case result do
      {:ok, %Scan{} = failed} ->
        broadcast_change(failed)
        failed

      {:ok, nil} ->
        nil
    end
  end

  defp reading_error(:not_found), do: "The scan PDF is missing from storage."
  defp reading_error(reason), do: "Reading failed: #{inspect(reason)}"

  defp write_files(scan, pages) do
    Enum.reduce_while(pages, {:ok, []}, fn page, {:ok, written} ->
      entries = file_entries(scan, page)

      case write_entries(entries) do
        :ok ->
          {:cont, {:ok, Enum.map(entries, &elem(&1, 0)) ++ written}}

        {:error, reason} ->
          keys = Enum.map(entries, &elem(&1, 0)) ++ written
          {:halt, {:error, reason, keys}}
      end
    end)
  end

  defp write_entries(entries) do
    Enum.reduce_while(entries, :ok, fn {key, body}, :ok ->
      case Storage.put(key, body) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp file_entries(scan, %PageRead{} = page) do
    image = {page_image_key(scan, page.number), page.image}

    row_entries =
      page.rows
      |> Enum.flat_map(fn %RowRead{} = row ->
        row_entries(scan, page.number, row)
      end)

    [image | row_entries]
  end

  defp row_entries(scan, page_number, %RowRead{} = row) do
    cells =
      row.cells
      |> Enum.reject(&is_nil(&1.crop))
      |> Enum.map(fn %CellRead{} = cell ->
        {cell_key(scan, page_number, row.number, cell.position), cell.crop}
      end)

    boxes =
      row.boxes
      |> Enum.reject(&is_nil(&1.crop))
      |> Enum.map(fn %BoxRead{} = box ->
        {box_key(scan, page_number, row.number, box), box.crop}
      end)

    cells ++ boxes
  end

  # The spec's order: page reads become rows, purchases and cash paid box reads,
  # duplicate detection runs, and only then the scan is in review.
  defp store_pages(scan, pages, directory) do
    Enum.each(pages, &insert_page(scan, &1))

    updated =
      scan
      |> Ecto.Changeset.change(
        status: "in_review",
        page_count: length(pages),
        read_error: nil
      )
      |> Repo.update!()

    case Ledger.ingest_scan(updated, directory_lookups: directory) do
      {:ok, stored} -> {:stored, stored}
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp insert_page(scan, %PageRead{} = page) do
    attrs = %{
      scan_id: scan.id,
      number: page.number,
      status: to_string(page.status),
      image_key: page_image_key(scan, page.number),
      read: page_read_map(scan, page)
    }

    case Repo.insert(Page.changeset(%Page{}, attrs)) do
      {:ok, _page} -> :ok
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp page_read_map(scan, %PageRead{} = page) do
    %{
      "number" => page.number,
      "status" => to_string(page.status),
      "width_px" => page.width_px,
      "height_px" => page.height_px,
      "dpi" => page.dpi,
      "template" => inspect(page.template),
      "template_version" => page.template_version,
      "markers" => page.markers,
      "rows" => Enum.map(page.rows, &row_read_map(scan, page.number, &1))
    }
  end

  defp row_read_map(scan, page_number, %RowRead{} = row) do
    %{
      "number" => row.number,
      "kind" => to_string(row.kind),
      "sid" => row.sid,
      "sid_source" => to_string(row.sid_source),
      "cells" =>
        Enum.map(row.cells, fn %CellRead{} = cell ->
          %{
            "position" => cell.position,
            "char" => cell.char,
            "score" => cell.score,
            "crop_key" =>
              if(cell.crop, do: cell_key(scan, page_number, row.number, cell.position))
          }
        end),
      "boxes" => Enum.map(row.boxes, &box_read_map(scan, page_number, row.number, &1))
    }
  end

  defp box_read_map(scan, page_number, row_number, %BoxRead{} = box) do
    %{
      "kind" => to_string(box.kind),
      "number" => box.number,
      "amount" => amount_string(box.amount),
      "characters" => box.characters,
      "score" => box.score,
      "cuts" => box.cuts,
      "crop_key" => if(box.crop, do: box_key(scan, page_number, row_number, box))
    }
  end

  defp box_key(scan, page_number, row_number, %BoxRead{} = box),
    do: box_key(scan, page_number, row_number, box.kind, box.number)

  defp box_key(scan, page_number, row_number, kind, number),
    do: "scans/#{scan.id}/pages/#{page_number}/boxes/#{row_number}_#{kind}_#{number}.png"

  defp cell_key(scan, page_number, row_number, position) do
    "scans/#{scan.id}/pages/#{page_number}/cells/#{row_number}_#{position}.png"
  end

  defp files(scan) do
    [
      pdf_key(scan)
      | Enum.flat_map(scan.pages, fn page -> [page.image_key | read_keys(page.read)] end)
    ]
  end

  defp read_keys(read) do
    read
    |> Map.get("rows", [])
    |> Enum.flat_map(fn row ->
      cell_keys = row |> Map.get("cells", []) |> Enum.map(& &1["crop_key"])
      box_keys = row |> Map.get("boxes", []) |> Enum.map(& &1["crop_key"])
      cell_keys ++ box_keys
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp amount_string(nil), do: nil
  defp amount_string(%Decimal{} = amount), do: Decimal.to_string(amount, :normal)

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp actor_id(%AuditLog{user_id: nil, user: %{id: id}}), do: id
  defp actor_id(%AuditLog{user_id: id}), do: id

  defp stringify_keys(attrs) do
    Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
  end
end
