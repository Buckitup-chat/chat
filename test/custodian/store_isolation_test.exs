defmodule Custodian.StoreIsolationTest do
  @moduledoc "A node's shares never leave it: nothing that reads, syncs or replicates knows its tables."

  use ChatWeb.DataCase, async: true

  alias Chat.Data.Shapes
  alias Chat.Storage.Link.Filter

  setup do
    %{rows: rows} =
      Repo.query!("""
      SELECT table_name FROM information_schema.tables
      WHERE table_schema = 'public' AND table_name LIKE 'recovery\\_node\\_%'
      """)

    node_tables = List.flatten(rows)
    assert "recovery_node_shares" in node_tables

    %{node_tables: node_tables}
  end

  test "no shape serves or ingests a node table", %{node_tables: node_tables} do
    shape_tables =
      for shape <- Shapes.all(),
          schema <- [shape.schema_module() | List.wrap(shape.versions_schema())],
          do: schema.__schema__(:source)

    assert [] == common(shape_tables, node_tables)
    assert [] == common(Shapes.readable_tables(), node_tables)
  end

  test "no peer sync or storage link carries a node table", %{node_tables: node_tables} do
    assert [] == common(Shapes.sync_tables(), node_tables)
    assert [] == common(Filter.tables(:all), node_tables)
  end

  # `pg_publication_tables` also lists what a `FOR ALL TABLES` publication covers
  test "no publication covers a node table", %{node_tables: node_tables} do
    %{rows: rows} = Repo.query!("SELECT tablename FROM pg_publication_tables")

    assert [_ | _] = rows
    assert [] == rows |> List.flatten() |> common(node_tables)
  end

  defp common(tables, node_tables), do: Enum.filter(tables, &(&1 in node_tables))
end
