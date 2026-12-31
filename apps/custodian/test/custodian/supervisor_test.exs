defmodule Custodian.SupervisorTest do
  @moduledoc "Not async: the node and its key are one per VM."

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.NodeFixtures

  alias Custodian.Api
  alias Custodian.KeyStore
  alias Custodian.Store
  alias Custodian.Test.MemoryKeyStore

  @depositor "0x" <> String.duplicate("a", 40)

  test "starts the node with a key and answers with its id" do
    start_node()

    assert {:ok, health} = Custodian.call(:health)
    assert health.nodeId == KeyStore.id()
    assert health.secrets == 0
  end

  test "counts promoted shares only" do
    :ok = KeyStore.load_or_create()
    :ok = Store.put(secret_id("1"), 1, "aa", @depositor, fresh_nonce())
    :ok = Store.stage(secret_id("2"), 1, "bb", @depositor, fresh_nonce())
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
    assert nil == MemoryKeyStore.private_key()

    assert_receive {:checked, 2}, 500
    await_node()
    assert {:ok, _} = Custodian.call(:health)
  end

  test "never serves a store a newer node has migrated, nor makes a key" do
    set_store_format(3)
    start_node(retry_after: 1)

    assert {:error, :not_running, _} = Custodian.call(:health)
    assert nil == MemoryKeyStore.private_key()

    # No retry: not even a store that became usable is looked at again
    set_store_format(2)
    Process.sleep(20)
    await_node()
    assert :error == Api.identity()
  end

  test "waits for the migrations of its store, and serves once the host says they ran" do
    test = self()
    configure_host(subscribe_migrations: fn -> send(test, {:subscribed, self()}) end)
    set_store_format(0)
    start_node()
    assert_received {:subscribed, api}
    assert {:ok, %{reason: :not_endorsed}} = Custodian.call(:info)
    refute Api.store_unusable?()

    set_store_format(2)
    send(api, {:store_migrated, :unit})
    await_node()
    assert {:ok, _} = Custodian.call(:health)
  end

  # Helpers

  defp start_node(opts \\ []) do
    start_supervised!({Custodian.Supervisor, opts})
    await_node()
  end
end
