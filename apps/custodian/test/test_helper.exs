alias Custodian.Test.Repo

# The node's tables are made by chat's migrations, as in production
migrations =
  for path <- Path.wildcard("../../priv/repo/migrations/*_recovery_node_*.exs"),
      [{migration, _}] = Code.require_file(path),
      {version, _} = path |> Path.basename() |> Integer.parse(),
      do: {version, migration}

case Repo.__adapter__().storage_up(Repo.config()) do
  :ok -> :ok
  {:error, :already_up} -> :ok
end

{:ok, _} = Repo.start_link()
Ecto.Migrator.run(Repo, migrations, :up, all: true, log: false)
Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)

ExUnit.start(capture_log: true)
