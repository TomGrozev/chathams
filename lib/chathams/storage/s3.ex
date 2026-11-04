defmodule Chathams.Storage.S3 do
  @moduledoc """
  Stores scan files in an S3 bucket.

  Deploy config holds the bucket, region, access key and secret. A custom
  `endpoint` switches to path-style requests against an S3-compatible
  service; without one the adapter uses the virtual-hosted AWS endpoint.

  Requests are signed with SigV4 through `:aws_signature` and sent with Req.
  `req_options` exists so a test can point the adapter at a stubbed HTTP
  endpoint.
  """

  @behaviour Chathams.Storage

  @service "s3"

  @impl Chathams.Storage
  def put(key, body, opts) do
    case request(:put, key, body, opts) do
      {:ok, %{status: status}} when status in [200, 201] -> :ok
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
      error -> error
    end
  end

  @impl Chathams.Storage
  def get(key, opts) do
    case request(:get, key, "", opts) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{status: 404}} -> {:error, :not_found}
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
      error -> error
    end
  end

  @impl Chathams.Storage
  def delete(key, opts) do
    case request(:delete, key, "", opts) do
      {:ok, %{status: status}} when status in [200, 204, 404] -> :ok
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
      error -> error
    end
  end

  defp request(method, key, body, opts) do
    url = url(key, opts)
    headers = signed_headers(method, url, body, opts)

    req =
      Req.new(
        method: method,
        url: url,
        body: body,
        headers: headers,
        decode_body: false,
        retry: false
      )
      |> Req.merge(Keyword.get(opts, :req_options, []))

    case Req.request(req) do
      {:ok, response} -> {:ok, response}
      {:error, reason} -> {:error, reason}
    end
  end

  defp signed_headers(method, url, body, opts) do
    uri = URI.parse(url)
    headers = [{"host", uri.host}]

    now = DateTime.utc_now()
    datetime = {{now.year, now.month, now.day}, {now.hour, now.minute, now.second}}

    :aws_signature.sign_v4(
      Keyword.fetch!(opts, :access_key_id),
      Keyword.fetch!(opts, :secret_access_key),
      Keyword.fetch!(opts, :region),
      @service,
      datetime,
      method |> Atom.to_string() |> String.upcase(),
      url,
      headers,
      body
    )
  end

  defp url(key, opts) do
    bucket = Keyword.fetch!(opts, :bucket)
    encoded_key = encode_key(key)

    case Keyword.get(opts, :endpoint) do
      nil ->
        region = Keyword.fetch!(opts, :region)
        "https://#{bucket}.s3.#{region}.amazonaws.com/#{encoded_key}"

      "" ->
        region = Keyword.fetch!(opts, :region)
        "https://#{bucket}.s3.#{region}.amazonaws.com/#{encoded_key}"

      endpoint ->
        endpoint |> String.trim_trailing("/") |> Kernel.<>("/#{bucket}/#{encoded_key}")
    end
  end

  # Keys are already limited to path-safe characters by the scan context, but
  # encode each segment so a name is never interpreted as part of the URL.
  defp encode_key(key) do
    key
    |> String.split("/")
    |> Enum.map_join("/", fn segment -> URI.encode(segment, &URI.char_unreserved?/1) end)
  end
end
