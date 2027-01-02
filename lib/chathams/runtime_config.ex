defmodule Chathams.RuntimeConfig do
  @moduledoc """
  Builders for the production settings that `config/runtime.exs` reads from the
  environment.
  """

  @doc """
  Builds the Swoosh mailer configuration from environment variables.

  Reads `MAIL_ADAPTER` ("smtp"), `SMTP_RELAY`, `SMTP_PORT`, `SMTP_SSL`,
  `SMTP_TLS`, `SMTP_AUTH`, `SMTP_USERNAME` and `SMTP_PASSWORD`.

  Refuses `MAIL_ADAPTER=local`: the in-memory adapter makes the app look as if
  it sent mail that reaches nobody.
  """
  @spec mailer_options(map()) :: Keyword.t()
  def mailer_options(env) do
    case env_value(env, "MAIL_ADAPTER", "smtp") do
      "smtp" ->
        smtp_options(env)

      "local" ->
        raise """
        environment variable MAIL_ADAPTER=local stores mail in memory and sends nothing.
        Set MAIL_ADAPTER=smtp and SMTP_RELAY.
        See README.md, section "Deploy", for the full environment contract.
        """

      other ->
        raise """
        environment variable MAIL_ADAPTER must be "smtp", got: #{inspect(other)}
        """
    end
  end

  @doc """
  Puts `time_zone` in every Oban Cron plugin's options.

  Oban reads the time zone from the Cron plugin and drops a top-level Oban
  `:timezone` when the crontab lives in the plugin.
  """
  @spec cron_time_zone([term()], String.t()) :: [term()]
  def cron_time_zone(plugins, time_zone) do
    Enum.map(plugins, fn
      {plugin, options} when plugin in [Oban.Cron, Oban.Plugins.Cron] ->
        {plugin, Keyword.put(options, :timezone, time_zone)}

      plugin ->
        plugin
    end)
  end

  defp smtp_options(env) do
    relay = required_env(env, "SMTP_RELAY")
    username = env_value(env, "SMTP_USERNAME")
    password = env_value(env, "SMTP_PASSWORD")
    ssl? = env_value(env, "SMTP_SSL", "false") in ~w(true 1)
    tls_options = tls_options(relay)

    [
      adapter: Swoosh.Adapters.SMTP,
      relay: relay,
      port: String.to_integer(env_value(env, "SMTP_PORT", if(ssl?, do: "465", else: "587"))),
      ssl: ssl?,
      tls: tls_mode(env_value(env, "SMTP_TLS", "if_available")),
      auth: auth_mode(env_value(env, "SMTP_AUTH", if(username, do: "always", else: "never"))),
      tls_options: tls_options
    ]
    |> maybe_put(:username, username)
    |> maybe_put(:password, password)
    |> maybe_put_sockopts(ssl?, tls_options)
  end

  # gen_smtp reads tls_options for STARTTLS and connects implicit TLS through
  # sockopts, so the same TLS options go there when ssl is on.
  defp maybe_put_sockopts(options, true, tls_options),
    do: Keyword.put(options, :sockopts, tls_options)

  defp maybe_put_sockopts(options, false, _tls_options), do: options

  # OTP 28 verifies peers by default, and gen_smtp supplies no CA certificates.
  defp tls_options(relay) do
    [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: String.to_charlist(relay),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)],
      depth: 3
    ]
  end

  defp tls_mode("always"), do: :always
  defp tls_mode("if_available"), do: :if_available
  defp tls_mode("never"), do: :never

  defp tls_mode(other) do
    raise """
    environment variable SMTP_TLS must be "always", "if_available" or "never", got: #{inspect(other)}
    """
  end

  defp auth_mode("always"), do: :always
  defp auth_mode("if_available"), do: :if_available
  defp auth_mode("never"), do: :never

  defp auth_mode(other) do
    raise """
    environment variable SMTP_AUTH must be "always", "if_available" or "never", got: #{inspect(other)}
    """
  end

  defp maybe_put(options, _key, nil), do: options
  defp maybe_put(options, key, value), do: Keyword.put(options, key, value)

  defp env_value(env, name, default \\ nil) do
    case Map.get(env, name) do
      value when value in [nil, ""] -> default
      value -> value
    end
  end

  defp required_env(env, name) do
    env_value(env, name) ||
      raise """
      environment variable #{name} is missing.
      See README.md, section "Deploy", for the full environment contract.
      """
  end
end
