defmodule Chathams.DirectoryFixtures do
  @moduledoc """
  Test helpers for Directory entries.

  Each fixture is stored in the in-memory Directory adapter as well as returned,
  so a test can search for it through `Chathams.Directory`.
  """

  alias Chathams.Directory.Entry
  alias Chathams.Directory.InMemory

  @doc """
  Stores and returns a Directory entry.
  """
  @spec entry_fixture(map()) :: Entry.t()
  def entry_fixture(attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{
        sid: unique_sid(),
        first_name: "Ada",
        last_name: "Lovelace",
        email: "ada.lovelace@example.com"
      })

    entry =
      attrs
      |> then(&struct(Entry, &1))

    InMemory.put(entry)
  end

  defp unique_sid do
    suffix =
      "0000"
      |> Kernel.<>(Integer.to_string(System.unique_integer([:positive])))
      |> String.slice(-4, 4)

    "DIR" <> suffix
  end
end
