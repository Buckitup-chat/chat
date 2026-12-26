defmodule Chat.Recovery.Node.StoreIsolationTest do
  @moduledoc "The node's and the indexer's tables are local: nothing that reads, syncs or replicates knows them."

  use ChatWeb.DataCase, async: true

  alias Chat.Data.Shapes
  alias Chat.Storage.Link.Filter

  setup do
    %{rows: rows} =
      Repo.query!("""
      SELECT table_name FROM information_schema.tables
      WHERE table_schema = 'public' AND table_name LIKE 'recovery\\_%'
      """)

    local_tables = List.flatten(rows)
    assert "recovery_node_shares" in local_tables
    assert "recovery_events" in local_tables

    %{local_tables: local_tables}
  end

  test "no shape serves or ingests a local table", %{local_tables: local_tables} do
    shape_tables =
      for shape <- Shapes.all(),
          schema <- [shape.schema_module() | List.wrap(shape.versions_schema())],
          do: schema.__schema__(:source)

    assert [] == common(shape_tables, local_tables)
    assert [] == common(Shapes.readable_tables(), local_tables)
  end

  test "no peer sync or storage link carries a local table", %{local_tables: local_tables} do
    assert [] == common(Shapes.sync_tables(), local_tables)
    assert [] == common(Filter.tables(:all), local_tables)
  end

  # `pg_publication_tables` also lists what a `FOR ALL TABLES` publication covers
  test "no publication covers a local table", %{local_tables: local_tables} do
    %{rows: rows} = Repo.query!("SELECT tablename FROM pg_publication_tables")

    assert [_ | _] = rows
    assert [] == rows |> List.flatten() |> common(local_tables)
  end

  defp common(tables, local_tables), do: Enum.filter(tables, &(&1 in local_tables))
end
