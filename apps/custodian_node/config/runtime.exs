import Config

# The repo alone: a command that starts no node needs it too
# (`CustodianNode.Isolation`). The rest is `CustodianNode.Config`'s.
if config_env() != :test do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  config :custodian_node, CustodianNode.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")
end
