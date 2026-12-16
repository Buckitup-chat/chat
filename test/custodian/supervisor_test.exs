defmodule Custodian.SupervisorTest do
  @moduledoc "Not async: the node and its key are one per VM."

  use ChatWeb.DataCase, async: false

  alias Chat.AdminDb
  alias Chat.Storage.Unit
  alias Custodian.Api
  alias Custodian.KeyStore
  alias Custodian.Store
  alias Phoenix.PubSub

  @key :recovery_node_key
  @depositor "0x" <> String.duplicate("a", 40)

  setup do
    delete_key()
    on_exit(&delete_key/0)
  end

  test "starts the node with a key and answers with its id" do
    start_node()

    assert {:ok, health} = Custodian.call(:health)
    assert health.nodeId == KeyStore.AdminDb.id()
    assert health.secrets == 0
  end

  test "counts promoted shares only" do
    :ok = Store.put(secret_id("1"), 1, "aa", @depositor)
    :ok = Store.stage(secret_id("2"), 1, "bb", @depositor)
    start_node()

    assert {:ok, %{secrets: 1}} = Custodian.call(:health)
  end

  defp secret_id(digit), do: "0x" <> String.duplicate(digit, 64)

  test "keeps its id over a stop, and does not answer while stopped" do
    start_node()
    {:ok, %{nodeId: id}} = Custodian.call(:health)

    :ok = stop_supervised(Custodian.Supervisor)
    assert {:error, :not_running, :not_endorsed} = Custodian.call(:health)

    start_node()
    assert {:ok, %{nodeId: ^id}} = Custodian.call(:health)
  end

  test "waits for a store that does not answer yet, then serves" do
    test = self()
    {:ok, checks} = Agent.start_link(fn -> 0 end)

    check_format = fn ->
      attempt = Agent.get_and_update(checks, &{&1, &1 + 1})
      send(test, {:checked, attempt})

      case attempt do
        0 -> raise "could not lookup Ecto repo"
        1 -> exit({:noproc, {GenServer, :call, []}})
        _ -> :ok
      end
    end

    start_node(check_format: check_format, retry_after: 20)
    assert :error == Api.identity()
    assert nil == AdminDb.get(@key)

    assert_receive {:checked, 2}, 500
    await_check()
    assert {:ok, _} = Custodian.call(:health)
  end

  test "never serves a store a newer node has migrated, nor makes a key" do
    set_format(2)
    start_node(retry_after: 1)

    assert {:error, :not_running, _} = Custodian.call(:health)
    assert nil == AdminDb.get(@key)

    # No retry: not even a store that became usable is looked at again
    set_format(1)
    Process.sleep(20)
    await_check()
    assert :error == Api.identity()
  end

  describe "a switch of the Default unit" do
    test "stops a node whose new store is unusable, and brings it back with a usable one" do
      start_node()
      {:ok, %{nodeId: id}} = Custodian.call(:health)

      set_format(2)
      switch_default()
      assert {:error, :not_running, _} = Custodian.call(:health)

      set_format(1)
      switch_default()
      assert {:ok, %{nodeId: ^id}} = Custodian.call(:health)
    end

    test "stops the node while the new store does not answer" do
      {:ok, answer} = Agent.start_link(fn -> :ok end)
      start_node(check_format: fn -> Agent.get(answer, & &1) end, retry_after: 60_000)
      assert {:ok, _} = Api.identity()

      Agent.update(answer, fn _ -> {:error, :down} end)
      switch_default()

      assert :error == Api.identity()
    end

    defp switch_default do
      PubSub.broadcast(Chat.PubSub, "storage", {:default_switched, Unit.internal()})
      await_check()
    end
  end

  # Helpers

  defp start_node(opts \\ []) do
    start_supervised!({Custodian.Supervisor, opts})
    await_check()
  end

  # `Api` answers once it has handled the check it was asked for before
  defp await_check, do: :sys.get_state(Api)

  defp set_format(format),
    do: Repo.query!("UPDATE recovery_node_meta SET store_format = $1", [format])

  defp delete_key, do: CubDB.delete(AdminDb.db(), @key)
end
