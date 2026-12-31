defmodule CustodianNode.Isolation do
  @moduledoc """
  Gives a node in its own process its own Postgres role
  (`pq_recovery_services` § Two ways to run): the role owns the node's tables,
  and chat's role has no grant on them, so code that runs in chat cannot read
  a share.

  Chat's migrations create the tables, so run this once after them, as a
  superuser: a role can hand a table only to a role it is a member of, and
  making chat's role a member of the node's would give chat its rights.
  Later migrations of these tables run as a superuser. Do not run all of chat's
  pending migrations that way: the tables they create would belong to the
  superuser and not to chat's role. The deploy step is defined in #1070.

      DATABASE_URL=ecto://postgres:PASSWORD@localhost/chat bin/custodian_node eval \\
        'CustodianNode.Isolation.run("recovery_node", "chat")'

  `DATABASE_URL` is the superuser's, for this run only. `eval` starts no node.
  """

  alias CustodianNode.Repo

  @tables ~W(recovery_node_shares recovery_node_nonces recovery_node_meta)

  @doc "The node's tables"
  @spec tables() :: [String.t()]
  def tables, do: @tables

  @doc "Runs `isolate/3` in a release whose node is not started"
  @spec run(String.t(), String.t()) :: :ok
  def run(node_role, chat_role) do
    {:ok, :ok, _apps} = Ecto.Migrator.with_repo(Repo, &isolate(&1, node_role, chat_role))

    :ok
  end

  @doc """
  Hands the node's tables to `node_role` and revokes every right of
  `chat_role` and `PUBLIC` on them. Both roles must exist.
  """
  @spec isolate(Ecto.Repo.t(), String.t(), String.t()) :: :ok
  def isolate(repo, node_role, chat_role) do
    tables = Enum.join(@tables, ", ")
    node_role = quote_ident(node_role)
    chat_role = quote_ident(chat_role)

    {:ok, :ok} =
      repo.transaction(fn ->
        for table <- @tables, do: repo.query!("ALTER TABLE #{table} OWNER TO #{node_role}")

        repo.query!("REVOKE ALL ON #{tables} FROM PUBLIC, #{chat_role}")
        repo.query!("GRANT SELECT, INSERT, UPDATE, DELETE ON #{tables} TO #{node_role}")

        :ok
      end)

    :ok
  end

  defp quote_ident(name), do: "\"" <> String.replace(name, "\"", "\"\"") <> "\""
end
