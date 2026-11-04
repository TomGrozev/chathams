defmodule Chathams.Storage do
  @moduledoc """
  The one interface to scan file storage.

  A storage adapter keeps opaque file bytes under a key. The adapters are
  `Chathams.Storage.Local` for a mounted disk volume (the default) and
  `Chathams.Storage.S3` for an S3 bucket. Deploy config picks one and holds
  its settings, so callers never know which adapter is in use.

  Keys are relative paths such as `scans/12/pages/1.png`. The scan context
  derives them, and the same key works on every adapter.
  """

  @typedoc "A relative path in the storage backend."
  @type key :: String.t()

  @doc "Stores `body` under `key`, replacing any existing bytes."
  @callback put(key(), binary(), keyword()) :: :ok | {:error, term()}

  @doc "Returns the bytes stored under `key`."
  @callback get(key(), keyword()) :: {:ok, binary()} | {:error, :not_found | term()}

  @doc "Deletes the bytes under `key`. Missing keys are not an error."
  @callback delete(key(), keyword()) :: :ok | {:error, term()}

  @doc "Stores `body` under `key`."
  @spec put(key(), binary()) :: :ok | {:error, term()}
  def put(key, body) when is_binary(key) and is_binary(body) do
    adapter().put(key, body, options())
  end

  @doc "Returns the bytes stored under `key`."
  @spec get(key()) :: {:ok, binary()} | {:error, :not_found | term()}
  def get(key) when is_binary(key) do
    adapter().get(key, options())
  end

  @doc "Deletes the bytes under `key`."
  @spec delete(key()) :: :ok | {:error, term()}
  def delete(key) when is_binary(key) do
    adapter().delete(key, options())
  end

  @doc """
  Deletes every key in the list, stopping at the first error.
  """
  @spec delete_many([key()]) :: :ok | {:error, term()}
  def delete_many(keys) when is_list(keys) do
    Enum.reduce_while(keys, :ok, fn key, :ok ->
      case delete(key) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  @doc """
  Returns the configured adapter and its settings.

  Read on every call so a test can swap the backend and deploy config always
  wins over the compile-time default.
  """
  @spec config() :: keyword()
  def config, do: Application.get_env(:chathams, __MODULE__, [])

  defp adapter do
    case Keyword.fetch!(config(), :adapter) do
      module when is_atom(module) -> module
      other -> raise ArgumentError, "storage adapter must be a module, got: #{inspect(other)}"
    end
  end

  defp options, do: Keyword.delete(config(), :adapter)
end
