import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/chathams start
#
# The Docker image sets it for you.
if System.get_env("PHX_SERVER") do
  config :chathams, ChathamsWeb.Endpoint, server: true
end

config :chathams, ChathamsWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :prod do
  # Every production value is read here and nowhere else. A value that the
  # deployment must supply calls required_env/1, which raises with the
  # variable name. A value with a safe default calls optional_env/2, and the
  # default is written next to the process env var in the comments below.
  required_env = fn name ->
    case System.get_env(name) do
      nil ->
        raise """
        environment variable #{name} is missing.
        See README.md, section "Deploy", for the full environment contract.
        """

      "" ->
        raise """
        environment variable #{name} is empty.
        See README.md, section "Deploy", for the full environment contract.
        """

      value ->
        value
    end
  end

  optional_env = fn name, default ->
    case System.get_env(name) do
      nil -> default
      "" -> default
      value -> value
    end
  end

  # ## Database
  #
  # DATABASE_URL is required, for example
  # ecto://USER:PASS@HOST/DATABASE
  # POOL_SIZE defaults to 10. ECTO_IPV6=true adds :inet6 to the socket options.
  config :chathams, Chathams.Repo,
    url: required_env.("DATABASE_URL"),
    pool_size: String.to_integer(optional_env.("POOL_SIZE", "10")),
    socket_options: if(System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: [])

  # The secret key base signs cookies and other secrets. Generate one with
  # `mix phx.gen.secret`. It is required.
  secret_key_base = required_env.("SECRET_KEY_BASE")

  # The public host name used in generated URLs. It is required.
  host = required_env.("PHX_HOST")

  # ## Time zone
  #
  # TIME_ZONE defaults to Etc/UTC. Reminders and other scheduled work use it,
  # and Elixir uses it for time zone conversion (`Tz.TimeZoneDatabase` is set
  # in config/config.exs). Use an IANA name such as Europe/London.
  config :chathams, :time_zone, optional_env.("TIME_ZONE", "Etc/UTC")

  # ## Directory
  #
  # The sid attribute is the one deploy setting shared by the Directory and
  # sign-in. It defaults to sAMAccountName. LDAP_HOST, LDAP_BASE_DN,
  # LDAP_BIND_DN, LDAP_BIND_PASSWORD and LDAP_CA_FILE are required because the
  # Directory is the source of staff identity in production. LDAP_PORT
  # defaults to 636 (LDAPS).
  sid_attribute = optional_env.("DIRECTORY_SID_ATTRIBUTE", "sAMAccountName")

  config :chathams, Chathams.Directory,
    adapter: Chathams.Directory.Ldap,
    sid_attribute: sid_attribute,
    host: required_env.("LDAP_HOST"),
    port: String.to_integer(optional_env.("LDAP_PORT", "636")),
    base_dn: required_env.("LDAP_BASE_DN"),
    bind_dn: required_env.("LDAP_BIND_DN"),
    bind_password: required_env.("LDAP_BIND_PASSWORD"),
    ca_file: required_env.("LDAP_CA_FILE")

  # ## AD FS
  #
  # AD FS is optional as a group: leave ADFS_ISSUER unset to deploy with local
  # password sign-in only. When ADFS_ISSUER is set, ADFS_CLIENT_ID and
  # ADFS_CLIENT_SECRET are required. ADFS_SCOPES defaults to
  # "openid allatclaims" (issue #13), which puts the sid claim in the ID token.
  # uid_field follows the Directory sid attribute, so Blank stores the sid as
  # the user's external_uid and ChathamsWeb.StaffAuth matches it to a staff
  # sid. The provider key :adfs is the provider ChathamsWeb.StaffAuth reads.
  # AD FS advertises no PKCE methods, so the override turns S256 on.
  # ponytail: issue #13 decides a form_post callback, but Blank's callback
  # route takes GET only (TomGrozev/blank#38), so this uses the default query
  # response. Add `authorization_params: %{response_mode: "form_post"}` and
  # `callback_methods: ["POST"]` once Blank accepts a POST callback.
  case System.get_env("ADFS_ISSUER") do
    blank when blank in [nil, ""] ->
      :ok

    issuer ->
      config :ueberauth_oidcc, :issuers, [
        %{
          name: :adfs,
          issuer: issuer,
          provider_configuration_opts: %{
            quirks: %{
              document_overrides: %{"code_challenge_methods_supported" => ["S256"]}
            }
          }
        }
      ]

      config :ueberauth, Ueberauth,
        providers: [
          adfs:
            {Ueberauth.Strategy.Oidcc,
             issuer: :adfs,
             client_id: required_env.("ADFS_CLIENT_ID"),
             client_secret: required_env.("ADFS_CLIENT_SECRET"),
             uid_field: sid_attribute,
             scopes:
               optional_env.("ADFS_SCOPES", "openid allatclaims")
               |> String.split(~r/\s+/, trim: true),
             callback_path: "/admin/auth/adfs/callback"}
        ]
  end

  # ## Mail
  #
  # MAIL_ADAPTER selects the Swoosh adapter: "smtp" (default) or "local"
  # (in-memory, for a staging host with no relay). SMTP_RELAY is required for
  # smtp. SMTP_PORT defaults to 587, SMTP_TLS to "if_available" and SMTP_AUTH
  # to "always" when a username is set, otherwise "never". SMTP_USERNAME and
  # SMTP_PASSWORD are optional unless the relay requires authentication.
  mail_adapter =
    case optional_env.("MAIL_ADAPTER", "smtp") do
      "smtp" ->
        Swoosh.Adapters.SMTP

      "local" ->
        Swoosh.Adapters.Local

      other ->
        raise """
        environment variable MAIL_ADAPTER must be "smtp" or "local", got: #{inspect(other)}
        """
    end

  smtp_username = System.get_env("SMTP_USERNAME")
  smtp_password = System.get_env("SMTP_PASSWORD")

  config :chathams, Chathams.Mailer,
    adapter: mail_adapter,
    relay: if(mail_adapter == Swoosh.Adapters.SMTP, do: required_env.("SMTP_RELAY")),
    port: String.to_integer(optional_env.("SMTP_PORT", "587")),
    username: smtp_username,
    password: smtp_password,
    tls: String.to_atom(optional_env.("SMTP_TLS", "if_available")),
    auth:
      String.to_atom(optional_env.("SMTP_AUTH", if(smtp_username, do: "always", else: "never")))

  # ## Scan file storage
  #
  # STORAGE_BACKEND selects the storage adapter: "local" (default) or "s3".
  # Local disk uses STORAGE_PATH, default /data/storage (the image creates that
  # directory on a volume). S3 requires STORAGE_BUCKET, STORAGE_ACCESS_KEY_ID
  # and STORAGE_SECRET_ACCESS_KEY. STORAGE_REGION defaults to us-east-1 and
  # STORAGE_ENDPOINT defaults to nil (AWS S3); set it for an S3-compatible
  # service. The adapters themselves are the scan upload ticket's work.
  case optional_env.("STORAGE_BACKEND", "local") do
    "local" ->
      config :chathams, Chathams.Storage,
        adapter: Chathams.Storage.Local,
        root: optional_env.("STORAGE_PATH", "/data/storage")

    "s3" ->
      config :chathams, Chathams.Storage,
        adapter: Chathams.Storage.S3,
        bucket: required_env.("STORAGE_BUCKET"),
        region: optional_env.("STORAGE_REGION", "us-east-1"),
        endpoint: System.get_env("STORAGE_ENDPOINT"),
        access_key_id: required_env.("STORAGE_ACCESS_KEY_ID"),
        secret_access_key: required_env.("STORAGE_SECRET_ACCESS_KEY")

    other ->
      raise """
      environment variable STORAGE_BACKEND must be "local" or "s3", got: #{inspect(other)}
      """
  end

  # ## Background jobs
  #
  # Oban owns background work. Reading a scan runs here, two jobs per host,
  # and the daily expiry and reminder runs have their own single queue.
  config :chathams, Oban,
    repo: Chathams.Repo,
    timezone: optional_env.("TIME_ZONE", "Etc/UTC"),
    queues: [scan_reading: 2, scan_expiry: 1, reminders: 1]

  config :chathams, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :chathams, ChathamsWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Bind on all interfaces inside the container.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base
end
