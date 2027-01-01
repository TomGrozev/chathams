defmodule Chathams.Directory.Ldap do
  @moduledoc """
  The production Directory adapter: LDAPS on port 636 with a service account
  bind and paged results.

  The connection settings come from the `Chathams.Directory` config: `:host`,
  `:port`, `:base_dn`, `:bind_dn`, `:bind_password` and `:ca_file`. The sid
  attribute is read through `Chathams.Directory.sid_attribute/0`, so the search
  uses the same setting as the rest of the app.

  Every function returns an error tuple instead of raising when the Directory
  is not configured or unreachable.
  """

  @behaviour Chathams.Directory

  alias Chathams.Directory
  alias Chathams.Directory.Entry

  @page_size 500
  @timeout 10_000

  @impl true
  @spec search(String.t()) :: {:ok, [Entry.t()]} | {:error, term()}
  def search(query) when is_binary(query) do
    query = String.trim(query)

    if query == "" do
      {:ok, []}
    else
      with {:ok, handle, config} <- connect() do
        try do
          pages = search_options(config, search_filter(query))
          paged_search(handle, pages, [])
        after
          :eldap.close(handle)
        end
      end
    end
  end

  @impl true
  @spec lookup(String.t()) :: {:ok, Entry.t()} | {:error, :not_found | term()}
  def lookup(sid) when is_binary(sid) do
    with {:ok, handle, config} <- connect() do
      try do
        filter =
          :eldap.equalityMatch(charlist(Directory.sid_attribute()), sid |> sid() |> charlist())

        options = search_options(config, filter) |> Keyword.put(:size_limit, 1)

        case :eldap.search(handle, options) do
          {:ok, {:eldap_search_result, entries, _referrals, _controls}} ->
            case entries |> Enum.map(&entry/1) |> Enum.reject(&is_nil/1) do
              [entry | _] -> {:ok, entry}
              [] -> {:error, :not_found}
            end

          {:error, reason} ->
            {:error, reason}

          other ->
            {:error, other}
        end
      after
        :eldap.close(handle)
      end
    end
  end

  defp connect do
    config = Directory.config()

    with :ok <- configured(config),
         {:ok, handle} <- open(config) do
      bind(handle, config)
    end
  end

  defp open(config) do
    :eldap.open(
      [{charlist(config[:host]), config[:port]}],
      ssl: true,
      sslopts: ssl_options(config),
      timeout: @timeout
    )
  end

  defp bind(handle, config) do
    case :eldap.simple_bind(
           handle,
           charlist(config[:bind_dn]),
           charlist(config[:bind_password])
         ) do
      :ok ->
        {:ok, handle, config}

      {:error, reason} ->
        :eldap.close(handle)
        {:error, reason}
    end
  end

  defp configured(config) do
    if Enum.all?([:host, :base_dn, :bind_dn, :bind_password, :ca_file], &present?(config[&1])) do
      :ok
    else
      {:error, :not_configured}
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp ssl_options(config) do
    [
      verify: :verify_peer,
      cacertfile: charlist(config[:ca_file]),
      server_name_indication: charlist(config[:host]),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]
  end

  defp search_options(config, filter) do
    [
      base: charlist(config[:base_dn]),
      filter: filter,
      scope: :eldap.wholeSubtree(),
      attributes:
        Enum.map(
          [Directory.sid_attribute(), "givenName", "sn", "mail", "displayName"],
          &charlist/1
        )
    ]
  end

  defp search_filter(query) do
    value = query |> escape() |> charlist()

    :eldap.or([
      :eldap.substrings(charlist(Directory.sid_attribute()), any: value),
      :eldap.substrings(~c"givenName", any: value),
      :eldap.substrings(~c"sn", any: value),
      :eldap.substrings(~c"displayName", any: value)
    ])
  end

  # RFC 4515 escaping for the characters that would change the filter.
  defp escape(value) do
    value
    |> String.replace("\\", "\\5c")
    |> String.replace("*", "\\2a")
    |> String.replace("(", "\\28")
    |> String.replace(")", "\\29")
    |> String.replace(<<0>>, "\\00")
  end

  defp paged_search(handle, options, collected, cookie \\ nil) do
    control = paged_control(cookie)

    case :eldap.search(handle, options, [control]) do
      {:ok, {:eldap_search_result, entries, _referrals, controls} = result} ->
        collected = collected ++ (entries |> Enum.map(&entry/1) |> Enum.reject(&is_nil/1))

        case next_cookie(result, controls) do
          cookie when cookie in [nil, [], "", <<>>, :asn1_NOVALUE] ->
            {:ok, sort(collected)}

          cookie ->
            paged_search(handle, options, collected, cookie)
        end

      {:error, reason} ->
        {:error, reason}

      other ->
        {:error, other}
    end
  end

  defp next_cookie(_result, controls) when not is_list(controls), do: nil

  defp next_cookie(result, _controls) do
    case :eldap.paged_result_cookie(result) do
      {:ok, cookie} -> cookie
      {:error, :no_cookie} -> nil
    end
  end

  defp paged_control(nil), do: :eldap.paged_result_control(@page_size)
  defp paged_control(cookie), do: :eldap.paged_result_control(@page_size, cookie)

  defp sort(entries), do: Enum.sort_by(entries, &{&1.last_name, &1.first_name})

  defp entry({:eldap_entry, _object_name, attributes}) do
    attributes =
      Map.new(attributes, fn {name, values} ->
        {name |> to_string() |> String.downcase(), first_value(values)}
      end)

    case attributes[sid_attribute_key()] do
      value when value in [nil, ""] ->
        nil

      value ->
        %Entry{
          sid: sid(value),
          first_name: attributes["givenname"],
          last_name: attributes["sn"],
          email: attributes["mail"]
        }
    end
  end

  defp sid_attribute_key, do: Directory.sid_attribute() |> String.downcase()

  defp first_value([value | _]), do: value(value)
  defp first_value(value), do: value(value)

  defp value(value) when is_binary(value), do: value
  defp value(value) when is_list(value), do: :erlang.list_to_binary(value)
  defp value(nil), do: nil

  defp sid(nil), do: nil
  defp sid(value), do: value |> to_string() |> String.trim() |> String.upcase()

  # :eldap encodes a list as raw octets, so a value must be the UTF-8 bytes of
  # the string, not its code points.
  defp charlist(value) when is_binary(value), do: :binary.bin_to_list(value)
  defp charlist(value), do: value
end
