# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# Configures the endpoint
config :chat, ChatWeb.Endpoint,
  url: [host: "localhost"],
  render_errors: [view: ChatWeb.ErrorView, accepts: ~w(html json), layout: false],
  pubsub_server: Chat.PubSub,
  live_view: [signing_salt: "N+hZlbsm"],
  allow_reset_data: true

# Configures the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :chat, Chat.Mailer, adapter: Swoosh.Adapters.Local

# Swoosh API client is needed for adapters other than SMTP.
# config :swoosh, :api_client, false

# Configure esbuild (the version is required)
# config :esbuild,
#   version: "0.24.2",
#   default: [
#     args:
#       ~w(js/app.js --bundle --target=es2022 --format=esm --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
#     cd: Path.expand("../assets", __DIR__),
#     env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
#   ]
#
# config :tailwind,
#   version: "3.0.12",
#   default: [
#     args: ~w(
#       --config=tailwind.config.js
#       --input=css/app.css
#       --output=../priv/static/assets/app.css
#     ),
#     cd: Path.expand("../assets", __DIR__)
#   ]

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Keep multi-megabyte file-chunk blobs out of request-parameter logging.
# Phoenix scrubs these keys at any nesting depth (they arrive nested inside
# ingest mutations); without this, logging a single chunk serializes ~5.5 MB
# of base64 through the Logger. Pairs with `log: false` on the chunk inserts
# in Chat.Data.File.
# Substring match: "auth_token" also covers encrypted_auth_token_b64 and the like
config :phoenix, :filter_parameters, [
  "password",
  "data_b64",
  "sig",
  "auth_token",
  "identity_b64",
  "secret_b64",
  "share_ecies",
  "target"
]

# Timezone config
config :tzdata, :autoupdate, :disabled
config :elixir, :time_zone_database, Tzdata.TimeZoneDatabase

config :chat,
  data_pid: nil,
  internal_root: "priv",
  write_budget: 1_000_000,
  flags: [],
  writable: :yes,
  env: config_env(),
  file_chunk_size: 10 * 1024 * 1024

# Storage unit roots (see Chat.Storage.Unit). Target (platform) uses
# internal_root: "/root", media_root: "/root/media" and the default "db" internal dir.
# internal_dir "data" keeps standalone CubDB at priv/data/v.10.1; dev and test override it.
config :chat, Chat.Storage,
  internal_root: "priv",
  internal_dir: "data",
  media_root: "priv/media"

config :chat, Chat.Db.ChangeTracker, expire_seconds: 31

config :chat,
  topic_to_platform: "chat->platform",
  topic_from_platform: "platform->chat",
  topic_to_zerotier: "-> zerotier"

# Uncomment the following line to enable db writing logging
# config :chat, :db_write_logging, true

config :mime, :types, %{
  "text/plain" => ["social_part", "data"],
  "application/zip" => ["fw"],
  "application/x-buckitup-fw-enc" => ["enc"],
  "text/event-stream" => ["event-stream"]
}

# Configure Ecto repos
config :chat, ecto_repos: [Chat.Repo]

config :phoenix_sync,
  env: config_env(),
  mode: :embedded,
  repo: Chat.Repo

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
