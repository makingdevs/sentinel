import Config

config :sentinel, :operational_coverage_enabled, false
config :sentinel, :media_cleanup_enabled, false
config :sentinel, :media_pause_root, Path.expand("../tmp/test-media-storage-control", __DIR__)

config :sentinel, :visitor_counting, start_manager: false
config :sentinel, :area_captures, start_manager: false

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :sentinel, Sentinel.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "sentinel_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  ownership_timeout: 300_000,
  # Concurrent callers share one sandbox connection; allow their short queries
  # to queue on busy development hosts instead of testing pool load shedding.
  queue_target: 1_000,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :sentinel, SentinelWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "1G/cOv1xgSrFO1vMg3/27FVqhkl+GnYTu2NPRFy5o8LlvaV5M9JFjcerPIw5VEW4",
  server: false

# In test we don't send emails
config :sentinel, Sentinel.Mailer, adapter: Swoosh.Adapters.Test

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
