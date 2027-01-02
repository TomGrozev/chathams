import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :chathams, Chathams.Repo,
  username: "postgres",
  password: "postgres",
  hostname: System.get_env("DB_HOST", "localhost"),
  database: "chathams_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :chathams, ChathamsWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "BTGWh2bYzznQVEqn5yYa8xkGl2u2tRGqm2BKBSWlBmpEbZBXw87GIA8L+MSu1TuL",
  server: false

# In test we don't send emails
config :chathams, Chathams.Mailer, adapter: Swoosh.Adapters.Test

# The test adapter holds Directory entries in memory.
config :chathams, Chathams.Directory, adapter: Chathams.Directory.InMemory

# Scan files go to a temporary directory. Tests never touch the real volume.
config :chathams, Chathams.Storage,
  adapter: Chathams.Storage.Local,
  root:
    Path.join(
      System.tmp_dir!(),
      "chathams-test-storage-#{System.get_env("MIX_TEST_PARTITION") || "0"}"
    )

# Oban never runs a job on its own in tests. The job tests call
# `Oban.Testing.perform_job/3`, and the upload tests assert the enqueued job.
# `testing: :manual` disables plugins too, so the dev cron entry never fires
# behind a test.
config :chathams, Oban,
  testing: :manual,
  queues: [scan_reading: 1, scan_expiry: 1, reminders: 1],
  plugins: []

# The PDF reader is slow; job and upload tests run on this stub
# and seam 2 tests start from page reads.
config :chathams, :scan_reader, Chathams.Scan.ReaderStub

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
