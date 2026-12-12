defmodule Custodian.EndorsedNodeTest do
  @moduledoc """
  When an endorsed node runs, under a connectivity switch of the test's own.

  Not async: the node and its owner are one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures

  alias Chat.Recovery.Connectivity
  alias Custodian.Endorsement
  alias Custodian.Runner
  alias Phoenix.PubSub

  @switch __MODULE__.Switch

  setup :allow_node

  setup do
    PubSub.subscribe(Chat.PubSub, Connectivity.topic(@switch))

    %{owner: create_owner()}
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

  # Helpers

  # Returns once the switch has handled its start, the node's start included
  defp start_switch(opts) do
    start_supervised!(
      {Connectivity.Supervisor, [name: @switch, services: [Runner.service()]] ++ opts}
    )

    Connectivity.online?(@switch)
  end

  defp internet(up?), do: send(@switch, {:platform_response, {:internet, up?}})

  defp endorse_node(owner) do
    {:ok, draft} = Endorsement.draft()
    :ok = owner |> endorsement(draft) |> Endorsement.accept()
  end

  # A started runner has tried to start the node once it answers
  defp node_runs? do
    if pid = Process.whereis(Runner), do: :sys.get_state(pid)

    match?({:ok, _}, Custodian.call(:health))
  end
end
