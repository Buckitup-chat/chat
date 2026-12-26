defmodule Chat.Recovery.Node.EndorsedNodeTest do
  @moduledoc """
  When an endorsed node runs, under a connectivity switch of the test's own.

  Not async: the node and its owner are one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryWitnessFixtures
  import Support.RetryHelper, only: [retry_until: 2]

  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Node
  alias Chat.Storage.Unit
  alias Custodian.Api
  alias Custodian.Endorsement
  alias Phoenix.PubSub

  @switch __MODULE__.Switch

  setup :allow_node

  setup do
    PubSub.subscribe(Chat.PubSub, Connectivity.topic(@switch))

    owner = create_owner()
    vouch_for_witness(owner)

    %{owner: owner}
  end

  test "a server starts an endorsed node at boot, and none without an endorsement", ctx do
    start_switch(always_online: true)
    refute node_runs?()

    endorse_node(ctx.owner)
    stop_supervised!(Connectivity.Supervisor)
    start_switch(always_online: true)

    assert node_runs?()
  end

  test "an endorsement stored while offline takes effect once online", ctx do
    start_switch(always_online: false, online_after: 10, offline_after: 10)

    endorse_node(ctx.owner)
    Connectivity.reconcile(@switch)
    Connectivity.online?(@switch)
    refute node_runs?()

    internet(true)
    assert_receive {:recovery_connectivity, true}, 500
    assert node_runs?()

    internet(false)
    assert_receive {:recovery_connectivity, false}, 500
    refute node_runs?()
  end

  test "going online starts no node without an endorsement" do
    start_switch(always_online: false, online_after: 10)

    internet(true)
    assert_receive {:recovery_connectivity, true}, 500
    refute node_runs?()
  end

  test "an endorsed node says its store is unusable", ctx do
    set_store_format(2)
    endorse_node(ctx.owner)
    start_switch(always_online: true)
    await_node()
    assert {:error, :not_running, :store_unusable} = Node.call(:health)
    assert {:error, :not_running, :store_unusable} = Node.call(:info)
  end

  test "a restarted node forgets that its store was unusable", ctx do
    set_store_format(2)
    endorse_node(ctx.owner)
    start_switch(always_online: true)
    await_node()
    assert Api.store_unusable?()

    stop_supervised!(Connectivity.Supervisor)
    refute Api.store_unusable?()

    set_store_format(1)
    start_switch(always_online: true)
    assert node_runs?()
  end

  test "an endorsed node on a store not migrated yet is starting, not unusable", ctx do
    set_store_format(0)
    endorse_node(ctx.owner)
    start_switch(always_online: true)
    await_node()

    assert {:error, :not_running, :starting} = Node.call(:health)
    refute Api.store_unusable?()
  end

  test "the node serves once the migrations of its store have run", ctx do
    set_store_format(0)
    endorse_node(ctx.owner)
    start_switch(always_online: true)
    await_node()

    set_store_format(1)
    migrated()

    retry_until(500, fn -> assert {:ok, _} = Node.call(:health) end)
  end

  test "a store of a newer format stays unusable after the migrations", ctx do
    set_store_format(2)
    endorse_node(ctx.owner)
    start_switch(always_online: true)
    await_node()

    migrated()
    :sys.get_state(Api)

    assert {:error, :not_running, :store_unusable} = Node.call(:health)
  end

  # Helpers

  defp migrated,
    do: PubSub.broadcast(Chat.PubSub, "storage", {:store_migrated, Unit.internal()})

  # Returns once the switch has handled its start, the node's start included
  defp start_switch(opts) do
    start_supervised!(
      {Connectivity.Supervisor, [name: @switch, services: [Node.service()]] ++ opts}
    )

    Connectivity.online?(@switch)
  end

  defp internet(up?), do: send(@switch, {:platform_response, {:internet, up?}})

  defp endorse_node(owner) do
    {:ok, draft} = Endorsement.draft()
    :ok = owner |> endorsement(draft) |> Endorsement.accept()
  end

  defp node_runs? do
    await_node()

    match?({:ok, _}, Node.call(:health))
  end
end
