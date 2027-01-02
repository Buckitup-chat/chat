defmodule Chat.Recovery.Node.WitnessDefaultUnitTest do
  @moduledoc """
  The owner's vouch for the KeyWitnessBot while a drive (`unit_a`) is attached,
  ejected or gone, and what wakes the watcher.

  Not async: the node, its owner and the Default unit are one per VM.
  """

  use Chat.Test.PgPairCase, mode: :sandbox, async: false

  import Chat.Test.DefaultUnitFixtures
  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryWitnessFixtures
  import Chat.Test.ReviewFixtures, only: [insert_user_card: 1]
  import Chat.Test.VouchChainFixtures, only: [vouch: 5]
  import Support.RetryHelper, only: [retry_until: 2]
  import Support.Rewire

  alias Chat.Recovery.Node.Witness
  alias Chat.Storage.Unit

  defmodule WitnessMock do
    @moduledoc "Tells the test of each check"

    def refresh do
      send(Application.fetch_env!(:chat, __MODULE__), :checked)
      Witness.refresh()
    end
  end

  rewire(Chat.Recovery.Node.Witness.Watcher, [{Witness, WitnessMock}, as: ToldWatcher])

  setup :beside_internal
  setup :allow_node

  setup do
    Application.put_env(:chat, WitnessMock, self())
    on_exit(fn -> Application.delete_env(:chat, WitnessMock) end)

    %{owner: create_owner()}
  end

  test "a vouch and a revoke stored on the drive count at once", ctx do
    switch_default(ctx.unit_a)

    vouch_for_witness(ctx.owner)
    assert {:ok, :released} == release()

    revoke_witness(ctx.owner)
    assert {:error, :not_running, :witness_not_vouched} == release()
  end

  test "a switch has the watcher go by the new Default's vouches", ctx do
    vouch_for_witness(ctx.owner)
    start_watcher()
    assert :vouched == Witness.known()

    switch_default(ctx.unit_a)
    retry_until(1_000, fn -> assert :not_vouched == Witness.known() end)

    switch_default(Unit.internal())
    retry_until(1_000, fn -> assert :vouched == Witness.known() end)
  end

  test "only a vouch for the bot wakes the watcher", ctx do
    alice = create_account("Alice")
    Enum.each([ctx.owner, alice], &insert_user_card/1)

    parties = %{
      hashes: %{owner: ctx.owner.user_hash, alice: alice.user_hash},
      identities: %{owner: ctx.owner, alice: alice}
    }

    start_watcher()

    vouch(parties, :owner, :alice, write_scope("dialog_keys"), [])
    refute_receive :checked, 50

    store_vouch(ctx.owner, write_scope("dialog_keys"))
    assert_receive :checked
  end

  @tag :capture_log
  test "a drive that is gone refuses the shares and the endorsement", ctx do
    vouch_for_witness(ctx.owner)
    assert {:ok, :released} == release()

    # Nothing runs under this unit's repo
    switch_default(Unit.usb("sdz", :main))

    for op <- [:deposit, :release, :endorse],
        do: assert({:error, :not_running, :store_unavailable} == ask(op))
  end

  # Helpers

  defp release, do: ask(:release)
  defp ask(op), do: Witness.guard(op, :proxy, fn -> {:ok, :released} end)

  defp start_watcher do
    start_supervised!({ToldWatcher, debounce: 1, switch: self()})
    :sys.get_state(ToldWatcher)
    assert_received :checked
  end
end
