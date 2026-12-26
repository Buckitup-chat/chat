import Config

if config_env() == :test do
  prefix =
    case System.get_env("MIX_TEST_PARTITION", "") do
      "" -> ""
      n -> "p#{n}_"
    end

  config :logger, level: :warning

  config :custodian_node, CustodianNode.Repo,
    username: "postgres",
    password: "postgres",
    hostname: "localhost",
    database: "#{prefix}custodian_node_test",
    pool: Ecto.Adapters.SQL.Sandbox,
    log: false
end

# At `debug` the repo logs every query with its parameters
if config_env() == :prod, do: config(:logger, level: :info)
