# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# IANA time zones. TIME_ZONE in config/runtime.exs selects the zone that
# reminders and other scheduled work run in.
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

config :chathams,
  ecto_repos: [Chathams.Repo],
  generators: [timestamp_type: :utc_datetime]

config :blank,
  endpoint: ChathamsWeb.Endpoint,
  repo: Chathams.Repo,
  use_local_timezone: true,
  non_admin_home: "/"

# Blank owns sign-in and the admin gate. `roles` makes Blank accept the admin
# role, and `admin_roles` lets Chathams admins into the panel. `policy_module`
# decides who passes the gate, since Blank's default policy denies everyone but
# a system admin. See `Chathams.Authorization.Policy`.
config :blank, :authorization,
  roles: [:admin],
  admin_roles: [:system_admin, :admin],
  policy_module: Chathams.Authorization.Policy

# The AD FS provider stores the configured sid claim as Blank's user
# `external_id`; StaffAuth matches that value to a staff sid. Runtime config
# replaces the claim name when DIRECTORY_SID_ATTRIBUTE is set.
config :blank, :identity, external_id_claim: %{adfs: "sAMAccountName"}

# Scan files. Deploy config in config/runtime.exs swaps in S3; the local disk
# adapter is the default and writes under the mounted volume.
config :chathams, Chathams.Storage,
  adapter: Chathams.Storage.Local,
  root: Path.expand("../tmp/scan_storage", __DIR__)

# Oban owns background work. Queues are here so dev and test start; deploy
# config sets the Cron plugin's time zone and the production queue sizes. Scan
# expiry and reminders run once a day; a test replaces the crontab with no
# plugins so nothing fires.
#
# Lifeline rescues jobs left executing by a killed or redeployed node. Measured
# here on 2 schedulers: one A4 sheet renders and reads in 4.2 s warm (5.7 s
# cold), and its PDF page is 60 KB. Estimated worst case at the 50 MB upload
# cap: about 840 such pages, or roughly 59 minutes. Real scans are larger per
# page, so fewer fit; two hours keeps a clear margin over the worst case and
# shortens the admin's wait for a stuck read.
config :chathams, Oban,
  repo: Chathams.Repo,
  queues: [scan_reading: 2, scan_expiry: 1, reminders: 1],
  plugins: [
    {Oban.Plugins.Lifeline, rescue_after: {2, :hours}},
    {Oban.Plugins.Cron,
     crontab: [
       {"0 3 * * *", Chathams.Scans.ExpiryWorker},
       {"0 8 * * *", Chathams.Reminders.Worker}
     ]}
  ]

# The Directory. The sid attribute is one deploy setting; `Chathams.Directory`
# is the only reader of it. Test config swaps the adapter for the in-memory one.
config :chathams, Chathams.Directory,
  adapter: Chathams.Directory.Ldap,
  sid_attribute: "sAMAccountName",
  host: "localhost",
  port: 636,
  base_dn: "",
  bind_dn: "",
  bind_password: "",
  ca_file: nil

# Configure the endpoint
config :chathams, ChathamsWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: ChathamsWeb.ErrorHTML, json: ChathamsWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Chathams.PubSub,
  live_view: [signing_salt: "xOla2TDv"]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :chathams, Chathams.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  chathams: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  chathams: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
