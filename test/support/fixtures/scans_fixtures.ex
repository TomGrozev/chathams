defmodule Chathams.ScansFixtures do
  @moduledoc """
  Test helpers for scans.

  `scan_fixture/1` inserts a scan directly with a chosen status, which lets a
  test set up a posted or failed scan that no public function produces yet.
  `upload_fixture/1` goes through the real upload path.
  """

  alias Chathams.Repo
  alias Chathams.Scans
  alias Chathams.Scans.Scan

  @doc "Uploads a scan through `Chathams.Scans.upload_scan/3` with unique bytes."
  @spec upload_fixture(map()) :: Scan.t()
  def upload_fixture(attrs \\ %{}) do
    attrs = Enum.into(attrs, %{})

    pdf =
      Map.get_lazy(attrs, :pdf, fn -> "%PDF-1.4 fixture #{System.unique_integer([:positive])}" end)

    attrs =
      attrs
      |> Map.delete(:pdf)
      |> Enum.into(%{
        collected_on: Date.utc_today(),
        original_file_name: "scan-#{System.unique_integer([:positive])}.pdf"
      })

    {:ok, scan} = Scans.upload_scan(attrs, pdf)
    scan
  end

  @doc "Inserts a scan with the given status and fields."
  @spec scan_fixture(map()) :: Scan.t()
  def scan_fixture(attrs \\ %{}) do
    attrs =
      attrs
      |> Enum.into(%{
        collected_on: Date.utc_today(),
        original_file_name: "scan.pdf",
        status: "in_review",
        uploaded_at: DateTime.utc_now() |> DateTime.truncate(:second),
        file_sha256: unique_hash()
      })
      |> truncate_datetimes()

    %Scan{}
    |> Ecto.Changeset.change(attrs)
    |> Repo.insert!()
    |> Repo.preload(pages: true)
  end

  # The schemas store `:utc_datetime`, which rejects microseconds.
  defp truncate_datetimes(attrs) do
    Map.new(attrs, fn
      {key, %DateTime{} = value} when key in [:uploaded_at, :posted_at, :files_expired_at] ->
        {key, DateTime.truncate(value, :second)}

      other ->
        other
    end)
  end

  defp unique_hash do
    :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower)
  end
end
