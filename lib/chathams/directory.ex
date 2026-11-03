defmodule Chathams.Directory do
  @moduledoc """
  The organisation's Directory, searched by name or sid.

  The module is a behaviour: `search/1` searches by name or sid and `lookup/1`
  finds one person by sid. The adapter is chosen by config, so production uses
  `Chathams.Directory.Ldap` and tests use `Chathams.Directory.InMemory`.

  The deploy setting `:sid_attribute` names the Directory attribute that holds
  the sid. It defaults to `sAMAccountName`. This module reads it in one place
  and `sid_attribute/0` is the only reader, so the Directory search and
  Blank's identity field cannot disagree.
  """

  alias Chathams.Directory.Entry

  @callback search(query :: String.t()) :: {:ok, [Entry.t()]} | {:error, term()}
  @callback lookup(sid :: String.t()) :: {:ok, Entry.t()} | {:error, :not_found | term()}

  @doc """
  Searches the Directory by name or sid.

  A blank query returns no entries without contacting the Directory. The
  comparison is case-insensitive and matches part of a name or sid.
  """
  @spec search(String.t()) :: {:ok, [Entry.t()]} | {:error, term()}
  def search(query) when is_binary(query), do: adapter().search(query)

  @doc """
  Finds the person whose sid is `sid`.
  """
  @spec lookup(String.t()) :: {:ok, Entry.t()} | {:error, :not_found | term()}
  def lookup(sid) when is_binary(sid), do: adapter().lookup(sid)

  @doc """
  Names the Directory attribute that holds the sid.

  This is the single reader of the deploy setting, default `sAMAccountName`.
  """
  @spec sid_attribute() :: String.t()
  def sid_attribute, do: Keyword.fetch!(config(), :sid_attribute)

  @doc false
  @spec config() :: keyword()
  def config, do: Application.fetch_env!(:chathams, __MODULE__)

  defp adapter, do: Keyword.fetch!(config(), :adapter)
end
