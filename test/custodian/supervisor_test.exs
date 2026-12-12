defmodule Custodian.SupervisorTest do
  @moduledoc "Not async: the node and its key are one per VM."

  use ChatWeb.DataCase, async: false

  alias Chat.AdminDb
  alias Custodian.KeyStore
  alias Custodian.Store

  @key :recovery_node_key
  @depositor "0x" <> String.duplicate("a", 40)

  setup do
    delete_key()
    on_exit(&delete_key/0)
  end

  test "starts the node with a key and answers with its id" do
    start_supervised!(Custodian.Supervisor)

    assert {:ok, health} = Custodian.call(:health)
    assert health.nodeId == KeyStore.AdminDb.id()
    assert health.secrets == 0
  end

  test "counts promoted shares only" do
    :ok = Store.put(secret_id("1"), 1, "aa", @depositor)
    :ok = Store.stage(secret_id("2"), 1, "bb", @depositor)
    start_supervised!(Custodian.Supervisor)

    assert {:ok, %{secrets: 1}} = Custodian.call(:health)
  end

  defp secret_id(digit), do: "0x" <> String.duplicate(digit, 64)

  test "keeps its id over a stop, and does not answer while stopped" do
    start_supervised!(Custodian.Supervisor)
    {:ok, %{nodeId: id}} = Custodian.call(:health)

    :ok = stop_supervised(Custodian.Supervisor)
    assert {:error, :not_running, :not_endorsed} = Custodian.call(:health)

    start_supervised!(Custodian.Supervisor)
    assert {:ok, %{nodeId: ^id}} = Custodian.call(:health)
  end

  test "does not start on a store a newer node has migrated, nor make a key" do
    Repo.query!("UPDATE recovery_node_meta SET store_format = store_format + 1")

    assert {:error, {:store_format, 2}} = Custodian.Supervisor.start_link()
    assert {:error, :not_running, _} = Custodian.call(:health)
    assert nil == AdminDb.get(@key)
  end

  # Helpers

  defp delete_key, do: CubDB.delete(AdminDb.db(), @key)
end
