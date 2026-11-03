defmodule Chathams.Directory.InMemory do
  @moduledoc """
  The Directory adapter the tests drive.

  It keeps Directory entries in a named `Agent` instead of talking to LDAPS.
  Each test that needs it starts it with `start_supervised!/1` and seeds entries
  through `put/1`.
  """

  @behaviour Chathams.Directory

  use Agent

  alias Chathams.Directory.Entry

  @spec start_link(term()) :: Agent.on_start()
  def start_link(_opts), do: Agent.start_link(fn -> [] end, name: __MODULE__)

  @doc """
  Removes every entry.
  """
  @spec reset() :: :ok
  def reset, do: Agent.update(__MODULE__, fn _entries -> [] end)

  @doc """
  Stores an entry, replacing any entry with the same sid.
  """
  @spec put(Entry.t()) :: Entry.t()
  def put(%Entry{} = entry) do
    Agent.update(__MODULE__, fn entries ->
      Enum.reject(entries, &(normalize(&1.sid) == normalize(entry.sid))) ++ [entry]
    end)

    entry
  end

  @impl true
  @spec search(String.t()) :: {:ok, [Entry.t()]}
  def search(query) when is_binary(query) do
    query = query |> String.trim() |> String.downcase()

    entries =
      if query == "" do
        []
      else
        __MODULE__
        |> Agent.get(& &1)
        |> Enum.filter(&matches?(&1, query))
        |> Enum.sort_by(&{&1.last_name, &1.first_name})
      end

    {:ok, entries}
  end

  @impl true
  @spec lookup(String.t()) :: {:ok, Entry.t()} | {:error, :not_found}
  def lookup(sid) when is_binary(sid) do
    sid = normalize(sid)

    case Agent.get(__MODULE__, fn entries -> Enum.find(entries, &(normalize(&1.sid) == sid)) end) do
      nil -> {:error, :not_found}
      entry -> {:ok, entry}
    end
  end

  defp matches?(entry, query) do
    [entry.sid, entry.first_name, entry.last_name, "#{entry.first_name} #{entry.last_name}"]
    |> Enum.any?(fn value ->
      value
      |> to_string()
      |> String.downcase()
      |> String.contains?(query)
    end)
  end

  defp normalize(nil), do: nil
  defp normalize(sid), do: sid |> String.trim() |> String.upcase()
end
