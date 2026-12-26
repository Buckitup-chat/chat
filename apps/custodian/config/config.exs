import Config

# Read in the library's own tests only: a dependency's config is not read
if config_env() == :test do
  prefix =
    case System.get_env("MIX_TEST_PARTITION", "") do
      "" -> ""
      n -> "p#{n}_"
    end

  config :logger, level: :warning

  config :custodian, Custodian.Test.Repo,
    username: "postgres",
    password: "postgres",
    hostname: "localhost",
    database: "#{prefix}custodian_test",
    pool: Ecto.Adapters.SQL.Sandbox,
    log: false
end
