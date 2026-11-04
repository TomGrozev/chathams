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
      File.write(path, body)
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
