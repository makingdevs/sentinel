import Config

# Tests never inherit a live backend or credentials from a developer shell.
storage_backend =
  if config_env() == :test,
    do: "local",
    else: System.get_env("SENTINEL_STORAGE_BACKEND", "local")

case storage_backend do
  "local" ->
    config :sentinel, :media_storage, backend: :local

  "s3" ->
    region = System.fetch_env!("AWS_REGION")
    bucket = System.fetch_env!("S3_BUCKET")
    prefix = System.get_env("S3_PREFIX", Atom.to_string(config_env()))

    unless Regex.match?(~r/\A[a-z]{2}-[a-z0-9-]+-\d\z/, region) and
             Regex.match?(~r/\A[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z/, bucket) and
             Regex.match?(~r/\A[a-zA-Z0-9_-]+(?:\/[a-zA-Z0-9_-]+)*\z/, prefix) do
      raise "Invalid S3 region, bucket or prefix"
    end

    for name <- ~w(AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY) do
      if System.get_env(name) in [nil, ""], do: raise("Missing #{name} for S3 storage")
    end

    config :sentinel, :media_storage,
      backend: :s3,
      region: region,
      bucket: bucket,
      s3_prefix: prefix

  _ ->
    raise "SENTINEL_STORAGE_BACKEND must be local or s3"
end

config :sentinel, :monitoring,
  hls_directory: System.get_env("CAMERA_HLS_DIRECTORY", Path.expand("../tmp/hls", __DIR__))

config :sentinel, :detection,
  python: System.get_env("DETECTION_PYTHON", Path.expand("../.venv/bin/python", __DIR__)),
  model_directory: System.get_env("DETECTION_MODEL_DIRECTORY", Path.expand("../models", __DIR__)),
  worker_script:
    System.get_env("DETECTION_WORKER_SCRIPT", Path.expand("../python/worker.py", __DIR__))

visitor_integer = fn name, default, range ->
  case Integer.parse(System.get_env(name, to_string(default))) do
    {value, ""} ->
      if value in range, do: value, else: raise("#{name} outside permitted range")

    _ ->
      raise "#{name} must be an integer"
  end
end

config :sentinel, :visitor_counting,
  snapshot_root:
    System.get_env("VISITOR_SNAPSHOT_ROOT", Path.expand("../tmp/visitor-snapshots", __DIR__)),
  max_cameras: visitor_integer.("VISITOR_MAX_CAMERAS", 2, 1..8),
  queue_capacity: visitor_integer.("VISITOR_QUEUE_CAPACITY", 8, 1..128),
  retention_days: visitor_integer.("VISITOR_RETENTION_DAYS", 7, 1..365)

config :sentinel, :area_captures,
  max_cameras: visitor_integer.("AREA_CAPTURE_MAX_CAMERAS", 2, 1..8),
  root: System.get_env("AREA_CAPTURE_ROOT", Path.expand("../tmp/area-captures", __DIR__)),
  absence_grace_ms: visitor_integer.("AREA_CAPTURE_ABSENCE_GRACE_MS", 10_000, 1_000..300_000),
  confirmation_ms: visitor_integer.("AREA_CAPTURE_CONFIRMATION_MS", 2_000, 100..30_000),
  decrease_confirmation_ms:
    visitor_integer.("AREA_CAPTURE_DECREASE_CONFIRMATION_MS", 5_000, 100..300_000),
  confirmation_samples: visitor_integer.("AREA_CAPTURE_CONFIRMATION_SAMPLES", 3, 2..100),
  min_interval_ms: visitor_integer.("AREA_CAPTURE_MIN_INTERVAL_MS", 10_000, 1_000..300_000),
  queue_capacity: visitor_integer.("AREA_CAPTURE_QUEUE_CAPACITY", 8, 1..128)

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
#     PHX_SERVER=true bin/sentinel start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :sentinel, SentinelWeb.Endpoint, server: true
end

config :sentinel, SentinelWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :sentinel, SentinelWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        # Gettext translations
        ~r"priv/gettext/.*\.po$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/sentinel_web/router\.ex$",
        ~r"lib/sentinel_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :sentinel, Sentinel.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :sentinel, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :sentinel, SentinelWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :sentinel, SentinelWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :sentinel, SentinelWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :sentinel, Sentinel.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end
