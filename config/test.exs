import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :chat, ChatWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "ABUZKxav/bWgALTw9KJRhIKc03955IEvFKODEKAl8MdscEm5iNfRO0VyM88gxe7w",
  server: false

# In test we don't send emails.
config :chat, Chat.Mailer, adapter: Swoosh.Adapters.Test

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

config :chat, :admin_cub_db_file, "priv/test_admin_db"

# Fixed firmware key (Chat.Firmware.Keys); real keys come from BUCKITUP_FW_KEYS in platform
config :chat,
       :firmware_keys_raw,
       "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"

# Internal CubDB stays at priv/test_db/v.10.1
config :chat, Chat.Storage,
  internal_root: "priv",
  internal_dir: "test_db",
  media_root: "priv/test_media",
  # PgPairCase units (Chat.Test.PgPairHelper.unit_fixture/2)
  repos: %{"unit_a" => Chat.Test.UnitARepo, "unit_b" => Chat.Test.UnitBRepo}

config :chat, :admin_cub_db_auto_compact, false

config :chat,
  write_budget: 100_000_000,
  writable: :yes

config :chat, Chat.Db.ChangeTracker, expire_seconds: 3

config :chat, Chat.Storage.Pg.BatchSync.TableSync, retry_pause_ms: 1

# The app's switch must not start registered services behind a test's back
config :chat, Chat.Recovery.Connectivity, tick_every: :timer.hours(24)

# Configure your database for testing
config :phoenix_sync,
  env: config_env(),
  mode: :sandbox

# No HTTP server in tests — sandbox LiveViews read shapes via the embedded client
config :chat, :sync_stream_client, {Phoenix.Sync, :client!}

# MIX_TEST_PARTITION prefixes every test database (`p1_…`), so test runs in parallel worktrees
# don't collide. A prefix, not a suffix: cleanup matches databases/slots by name prefix.
db_prefix =
  case System.get_env("MIX_TEST_PARTITION", "") do
    "" -> ""
    n -> "p#{n}_"
  end

config :chat, Chat.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "#{db_prefix}chat_test",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10,
  ownership_timeout: 60_000,
  queue_target: 1000,
  # Disable connection awaiting in test environment for faster startup
  connect_timeout: 1000,
  handshake_timeout: 1000,
  prepare: :unnamed

# Two-database PG pair for sync/replication tests (Chat.Test.PgPairCase).
# Created, migrated and dropped by Chat.Test.PgPairHelper — not in :ecto_repos.
for {repo, database} <- [
      {Chat.Test.UnitARepo, "#{db_prefix}chat_test_unit_a"},
      {Chat.Test.UnitBRepo, "#{db_prefix}chat_test_unit_b"}
    ] do
  config :chat, repo,
    username: "postgres",
    password: "postgres",
    hostname: "localhost",
    database: database,
    pool: Ecto.Adapters.SQL.Sandbox,
    pool_size: 4,
    ownership_timeout: 60_000,
    prepare: :unnamed
end
