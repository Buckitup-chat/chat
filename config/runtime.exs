import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# Start the phoenix server if environment is set and running in a release
# if System.get_env("PHX_SERVER") && System.get_env("RELEASE_NAME") do
#   config :chat, ChatWeb.Endpoint, server: true
# end

# The custodian node's own release (Custodian.OwnProcess) runs no Electric:
# its Postgres role may read the node's tables only
if System.get_env("RECOVERY_NODE_MODE") == "process" do
  config :phoenix_sync, mode: :disabled
end

# Firmware encryption keys for server deploys (validated by Chat.Firmware.Keys at boot).
# Unset or empty → no keys (plain .fw only). Devices get keys from platform config, not from here.
with env when env != :test <- config_env(),
     raw when is_binary(raw) <- System.get_env("BUCKITUP_FW_KEYS") do
  config :chat, :firmware_keys_raw, raw
end

# Reverse proxies whose X-Forwarded-For is believed for per-client rate limits
# (ChatWeb.Utils.ClientIp), comma separated. Unset → none: the peer address counts.
with env when env != :test <- config_env(),
     raw when is_binary(raw) <- System.get_env("TRUSTED_PROXIES") do
  config :chat, :trusted_proxies, String.split(raw, ",", trim: true)
end

if config_env() == :dev do
  data_dir = System.get_env("DATA_DIR") || "priv/db"

  config :chat,
    admin_cub_db_file: "#{data_dir}/../admin_db_v2"

  # Internal CubDB stays at <DATA_DIR>/v.10.1
  config :chat, Chat.Storage,
    internal_root: Path.dirname(data_dir),
    internal_dir: Path.basename(data_dir)

  config :chat, ChatWeb.Endpoint,
    # Binding to loopback ipv4 address prevents access from other machines.
    # Change to `ip: {0, 0, 0, 0}` to allow access from other machines.
    http: [ip: {0, 0, 0, 0}, port: System.get_env("PORT") || 4444]
end

if config_env() == :prod do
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

  host =
    System.get_env("PHX_HOST") ||
      if System.get_env("APP_NAME") do
        "#{System.get_env("APP_NAME")}.gigalixirapp.com"
      end ||
      "buckitup.net"

  port = String.to_integer(System.get_env("PORT") || "4000")

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  config :chat, Chat.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")

  if System.get_env("APP_NAME") do
    config :chat, ChatWeb.Endpoint,
      url: [host: host, port: 443, scheme: "https"],
      http: [
        # Enable IPv6 and bind on all interfaces.
        # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
        # See the documentation on https://hexdocs.pm/plug_cowboy/Plug.Cowboy.html
        # for details about using IPv6 vs IPv4 and loopback vs public addresses.
        ip: {0, 0, 0, 0, 0, 0, 0, 0},
        port: port
      ],
      secret_key_base: secret_key_base
  end

  # ## Using releases
  #
  # If you are doing OTP releases, you need to instruct Phoenix
  # to start each relevant endpoint:
  #
  #     config :chat, ChatWeb.Endpoint, server: true
  #
  # Then you can assemble a release by calling `mix release`.
  # See `mix help release` for more information.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Also, you may need to configure the Swoosh API client of your choice if you
  # are not using SMTP. Here is an example of the configuration:
  #
  #     config :chat, Chat.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # For this example you need include a HTTP client required by Swoosh API client.
  # Swoosh supports Hackney and Finch out of the box:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Hackney
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.
end
