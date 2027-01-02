defmodule Chathams.Storage.Local do
  @moduledoc """
  Stores scan files on the local disk under one root directory.

  This is the default backend. Deploy config sets `root` to the mounted
  volume, and a test points it at a temporary directory.
  """

  @behaviour Chathams.Storage

  @impl Chathams.Storage
  def put(key, body, opts) do
    with {:ok, path} <- path(key, opts) do
      path |> Path.dirname() |> File.mkdir_p!()
      replace(path, body)
    end
  end

  @impl Chathams.Storage
  def get(key, opts) do
    with {:ok, path} <- path(key, opts) do
      case File.read(path) do
        {:ok, body} -> {:ok, body}
        {:error, :enoent} -> {:error, :not_found}
        error -> error
      end
    end
  end

  @impl Chathams.Storage
  def delete(key, opts) do
    with {:ok, path} <- path(key, opts) do
      case File.rm(path) do
        :ok -> :ok
        {:error, :enoent} -> :ok
        error -> error
      end
    end
  end

  # A repeated read writes over the files of a scan that may already be posted.
  # Writing beside the file and renaming keeps the old one whole when the disk
  # is full or the app stops part way.
  defp replace(path, body) do
    temporary = path <> "." <> Base.url_encode64(:crypto.strong_rand_bytes(9)) <> ".tmp"

    with :ok <- File.write(temporary, body),
         :ok <- File.rename(temporary, path) do
      :ok
    else
      error ->
        _ = File.rm(temporary)
        error
    end
  end

  # A key is joined under the root. `Path.expand` plus a prefix check keeps a
  # key such as "../secrets" from escaping the configured volume.
  defp path(key, opts) do
    root = Keyword.fetch!(opts, :root)

    if safe_key?(key) do
      path = Path.expand(key, root)

      if String.starts_with?(path, Path.expand(root) <> "/") do
        {:ok, path}
      else
        {:error, :invalid_key}
      end
    else
      {:error, :invalid_key}
    end
  end

  defp safe_key?(key) do
    is_binary(key) and key != "" and not String.starts_with?(key, "/") and
      not String.contains?(key, "..")
  end
end
