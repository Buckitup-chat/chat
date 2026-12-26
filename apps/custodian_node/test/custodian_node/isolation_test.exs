defmodule CustodianNode.IsolationTest do
  @moduledoc """
  A node in its own process has its own Postgres role: chat's cannot read the
  node's tables. Roles and grants are transactional, so the sandbox undoes them.
  Not async: handing a table over locks it until the test ends.
  """

  use CustodianNode.Test.DataCase, async: false

  alias CustodianNode.Isolation
  alias CustodianNode.Repo

  setup do
    suffix = System.unique_integer([:positive])
    node_role = "test_recovery_node_#{suffix}"
    chat_role = "test_chat_#{suffix}"

    Repo.query!(~s(CREATE ROLE "#{node_role}" NOLOGIN))
    Repo.query!(~s(CREATE ROLE "#{chat_role}" NOLOGIN))
    # Chat's role as it is before: it made the tables, so it reads them
    for table <- Isolation.tables(), do: Repo.query!(~s(GRANT ALL ON #{table} TO "#{chat_role}"))

    %{node_role: node_role, chat_role: chat_role}
  end

  test "chat's role cannot read or write the node's tables", ctx do
    assert :ok == as(ctx.chat_role, "SELECT count(*) FROM recovery_node_shares")

    :ok = Isolation.isolate(Repo, ctx.node_role, ctx.chat_role)

    for table <- Isolation.tables() do
      assert {:error, :insufficient_privilege} == as(ctx.chat_role, "SELECT * FROM #{table}")
      assert {:error, :insufficient_privilege} == as(ctx.chat_role, "DELETE FROM #{table}")
    end
  end

  test "the node's role owns and reads them", ctx do
    :ok = Isolation.run(ctx.node_role, ctx.chat_role)

    for table <- Isolation.tables() do
      assert :ok == as(ctx.node_role, "SELECT * FROM #{table}")
    end

    %{rows: owners} =
      Repo.query!("SELECT DISTINCT tableowner FROM pg_tables WHERE tablename = ANY($1)", [
        Isolation.tables()
      ])

    assert [[ctx.node_role]] == owners
  end

  # Runs `sql` as `role` in a savepoint, which a refusal rolls back
  defp as(role, sql) do
    Repo.transaction(fn ->
      Repo.query!(~s(SET LOCAL ROLE "#{role}"))
      Repo.query!(sql)
      Repo.query!("RESET ROLE")
    end)
    |> case do
      {:ok, _} -> :ok
    end
  rescue
    e in Postgrex.Error -> {:error, e.postgres.code}
  end
end
