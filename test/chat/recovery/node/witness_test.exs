defmodule Chat.Recovery.Node.WitnessTest do
  @moduledoc """
  The owner's vouch for the KeyWitnessBot as a condition of running a node.

  Not async: the node and its owner are one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryWitnessFixtures
  import Support.RetryHelper, only: [retry_until: 2]
  import Support.Rewire

  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Node
  alias Chat.Recovery.Node.Witness
  alias Chat.Recovery.Node.Witness.Watcher
  alias Chat.Recovery.TunnelClients
  alias Custodian.Endorsement
  alias Custodian.KeyStore
  alias Custodian.Runner

  @switch __MODULE__.Switch
  @secret_id "0x" <> String.duplicate("1", 64)

  defmodule DatabaseDownMock do
    def chain_distance(_owner, _subject, _scope, _depth), do: raise("no database")
  end

  rewire(Witness, [{Chat.Data.VouchToken, DatabaseDownMock}, as: DatabaseDownWitness])

  setup :allow_node

  setup do
    %{owner: create_owner()}
  end

  describe "check/0" do
    test "takes the owner's vouches for both shapes, and no fewer", ctx do
      assert :not_vouched == Witness.check()

      vouch_for_witness(ctx.owner, [:dialog_keys])
      assert :not_vouched == Witness.check()

      vouch_for_witness(ctx.owner, [:dialog_messages])
      assert :vouched == Witness.check()

      revoke_witness(ctx.owner, [:dialog_keys])
      assert :not_vouched == Witness.check()
    end

    test "takes a wider vouch of the owner that covers both", ctx do
      store_vouch(ctx.owner, write_scope("dialog_keys") |> String.replace(".dialog_keys", ""))

      assert :vouched == Witness.check()
    end

    test "takes no other account's vouch, nor any before there is an owner", ctx do
      vouch_for_witness(create_account("Stranger"))
      assert :not_vouched == Witness.check()

      vouch_for_witness(ctx.owner)
      allow_node()
      assert :not_vouched == Witness.check()
    end

    @tag :capture_log
    test "keeps the last answer when the database gives none", ctx do
      assert :unknown == DatabaseDownWitness.check()

      vouch_for_witness(ctx.owner)
      assert :vouched == Witness.check()

      # The rewired module has a store of its own: it stays without an answer
      assert :unknown == DatabaseDownWitness.check()
      assert :vouched == Witness.known()
    end
  end

  test "an endorsed node does not start without the vouches, and says why", ctx do
    endorse_node(ctx.owner)
    Witness.check()
    start_switch()

    refute Process.whereis(Runner)
    down = {:error, :not_running, :witness_not_vouched}
    for op <- [:health, :info, :deposit, :release], do: assert(down == Node.call(op))
    assert down == Node.call(:holding, %{"id" => @secret_id})
  end

  test "revoking a vouch stops the node and its tunnels, a new one starts them with the same key and shares",
       ctx do
    vouch_for_witness(ctx.owner)
    endorse_node(ctx.owner)
    start_switch()
    retry_until(1_000, fn -> assert {:ok, _} = Node.call(:health) end)
    assert Process.whereis(TunnelClients)

    owner_address = "0x" <> String.duplicate("a", 40)
    :ok = Custodian.Store.put(@secret_id, 1, "aa", owner_address, fresh_nonce())
    id = KeyStore.id()

    revoke_witness(ctx.owner, [:dialog_messages])
    notify_change()
    retry_until(1_000, fn -> refute Process.whereis(Runner) || Process.whereis(TunnelClients) end)
    assert {:error, :not_running, :witness_not_vouched} == Node.call(:release)

    vouch_for_witness(ctx.owner, [:dialog_messages])
    notify_change()
    retry_until(1_000, fn -> assert {:ok, %{nodeId: ^id, secrets: 1}} = Node.call(:health) end)
    assert {:ok, %{version: 1}} = Node.call(:holding, %{"id" => @secret_id})
    retry_until(1_000, fn -> assert Process.whereis(TunnelClients) end)
  end

  test "a vouch revoked while offline starts no node once online", ctx do
    vouch_for_witness(ctx.owner)
    endorse_node(ctx.owner)
    start_switch(always_online: false, online_after: 10, offline_after: 10)
    internet(true)
    retry_until(1_000, fn -> assert Process.whereis(Runner) end)

    internet(false)
    retry_until(1_000, fn -> refute Process.whereis(Runner) end)
    store_vouch(ctx.owner, write_scope("dialog_keys"), true)
    notify_change()
    retry_until(1_000, fn -> assert :not_vouched == Witness.known() end)

    internet(true)
    retry_until(1_000, fn -> assert Connectivity.online?(@switch) end)
    refute Process.whereis(Runner) || Process.whereis(TunnelClients)
  end

  defp internet(up?), do: send(@switch, {:platform_response, {:internet, up?}})

  test "a deposit or release reaches no node still up after the revocation", ctx do
    vouch_for_witness(ctx.owner)
    endorse_node(ctx.owner)
    start_switch()
    retry_until(1_000, fn -> assert {:ok, _} = Node.call(:health) end)

    revoke_witness(ctx.owner)

    assert Process.whereis(Runner)

    for op <- [:deposit, :release],
        do: assert({:error, :not_running, :witness_not_vouched} == Node.call(op))
  end

  # Helpers

  # What Postgres sends once the row is committed, which the sandbox never does
  # (`Chat.Recovery.Gateway.GatingNotifyTest`)
  defp notify_change,
    do: send(Watcher, {:notification, self(), make_ref(), "vouch_token_changed", ""})

  defp endorse_node(owner) do
    {:ok, draft} = Endorsement.draft()
    :ok = owner |> endorsement(draft) |> Endorsement.accept()
  end

  defp start_switch(opts \\ [always_online: true]) do
    services = Node.services(switch: @switch, debounce: 10)
    start_supervised!({Connectivity.Supervisor, [name: @switch, services: services] ++ opts})

    Connectivity.online?(@switch)
    await_node()
  end
end
