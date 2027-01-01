import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :volley, Volley.Repo,
  database: Path.expand("../volley_test.db", __DIR__),
  # One connection: SQLite allows a single writer, and with a pool of five the
  # suite failed about one run in three with "Database busy".
  pool_size: 1,
  pool: Ecto.Adapters.SQL.Sandbox

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :volley, VolleyWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "lSap5TzPzkLP5Tx7qJqu3PZmth/fyB5acwXjjoJ8Kif/r3P6C09VjoF3Neogeqy/",
  server: false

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

config :volley, background: false, skip_migrations: true, carrier: Volley.Carrier.Fake, direct_retry_unit_ms: 1, idle_tick_ms: 25, password_rounds: 1_000
