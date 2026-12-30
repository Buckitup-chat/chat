defmodule Chat.Recovery.Node.WitnessUnavailableTest do
  @moduledoc """
  The owner's vouch while the database fails or is slow to answer: what the
  node may still do, and which answer is kept.

  Not async: the node and its owner are one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryWitnessFixtures
  import Support.RetryHelper, only: [retry_until: 2]
  import Support.Rewire

  alias Chat.Data.VouchToken
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Recovery.Node.Witness
  alias Chat.Recovery.Node.Witness.Watcher

  @unavailable {:error, :not_running, :store_unavailable}

  defmodule VouchTokenMock do
    @moduledoc "Reads the real vouch, then runs the hook the test has set"

    def chain_distance(owner, subject, scope, depth) do
      distance = VouchToken.chain_distance(owner, subject, scope, depth)
      Application.get_env(:chat, __MODULE__, fn -> :ok end).()

      distance
    end
  end

  rewire(Witness, [{Chat.Data.VouchToken, VouchTokenMock}, as: HookedWitness])
  rewire(Watcher, [{Witness, HookedWitness}, as: HookedWatcher])

  setup :allow_node

  setup do
    on_exit(&database_up/0)

    %{owner: create_owner()}
  end

  describe "while the database is down" do
    @describetag :capture_log

    test "a deposit, a release and an endorsement are refused, whatever the last answer", ctx do
      vouch_for_witness(ctx.owner)
      assert :vouched == HookedWitness.refresh()
      database_down()

      for op <- [:deposit, :release, :endorse],
          do: assert(@unavailable == HookedWitness.guard(op, :proxy, &reach_node/0))

      refute_received :node_reached
    end

    test "the switch and /info go by the last answer", ctx do
      vouch_for_witness(ctx.owner)
      HookedWitness.refresh()
      database_down()

      assert :unknown == HookedWitness.refresh()
      assert :vouched == HookedWitness.known()
      assert {:ok, %{}} == HookedWitness.guard(:info, :proxy, &reach_node/0)
    end

    test "the watcher asks again until it learns of a revocation", ctx do
      vouch_for_witness(ctx.owner)
      start_supervised!({HookedWatcher, debounce: 1, retry_after: 10, switch: self()})
      :sys.get_state(HookedWatcher)
      assert :vouched == HookedWitness.known()

      database_down()
      revoke_witness(ctx.owner)
      send(HookedWatcher, {:notification, self(), make_ref(), "vouch_token_changed", ""})
      assert_receive :database_asked
      assert :vouched == HookedWitness.known()

      # No further notification comes
      database_up()
      retry_until(1_000, fn -> assert :not_vouched == HookedWitness.known() end)
    end
  end

  test "a slow check does not overwrite the answer of a later one", ctx do
    vouch_for_witness(ctx.owner)
    pause_after_read()
    slow = Task.async(&HookedWitness.refresh/0)
    assert_receive {:vouch_read, reader}

    database_up()
    # The shape the slow check has read already
    revoke_witness(ctx.owner, [hd(KeyWitnessBot.shapes())])
    assert :not_vouched == HookedWitness.refresh()

    send(reader, :go_on)
    assert :vouched == Task.await(slow)
    assert :not_vouched == HookedWitness.known()
  end

  defp pause_after_read do
    test = self()

    Application.put_env(:chat, VouchTokenMock, fn ->
      send(test, {:vouch_read, self()})
      receive do: (:go_on -> :ok)
    end)
  end

  test "a deposit or release leaves the kept answer alone, an endorsement renews it", ctx do
    HookedWitness.refresh()
    vouch_for_witness(ctx.owner)

    for op <- [:deposit, :release],
        do: assert({:ok, %{}} == HookedWitness.guard(op, :proxy, &reach_node/0))

    assert :not_vouched == HookedWitness.known()

    assert {:ok, %{}} == HookedWitness.guard(:endorse, :proxy, &reach_node/0)
    assert :vouched == HookedWitness.known()
  end

  # Helpers

  defp reach_node do
    send(self(), :node_reached)

    {:ok, %{}}
  end

  defp database_down do
    test = self()

    Application.put_env(:chat, VouchTokenMock, fn ->
      send(test, :database_asked)
      raise "no database"
    end)
  end

  defp database_up, do: Application.delete_env(:chat, VouchTokenMock)
end
