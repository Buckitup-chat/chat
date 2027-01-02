defmodule Chat.Recovery.Gateway.GatingDefaultUnitTest do
  @moduledoc """
  A gateway's open tunnels go by the vouches of the Default unit, a drive
  (`unit_a`) included.

  Not async: the device owner, the registries and the Default unit are one per VM.
  """

  use Chat.Test.PgPairCase, mode: :sandbox, async: false

  import Chat.Test.DefaultUnitFixtures
  import Chat.Test.RecoveryGatewayFixtures, only: [node_key: 0]
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0, create_owner: 0]
  import Chat.Test.ReviewFixtures, only: [insert_user_card: 1]
  import Chat.Test.VouchChainFixtures, only: [vouch: 5]

  alias Chat.AdminDb
  alias Chat.Recovery.Gateway.Gating
  alias Chat.Recovery.Gateway.Tunnels
  alias Chat.Storage.Unit

  setup :beside_internal

  setup %{unit_a: unit} do
    on_exit(fn -> CubDB.delete(AdminDb.db(), :pq_admin) end)
    owner = create_owner()
    operator = create_account()

    switch_default(unit)
    Enum.each([owner, operator], &insert_user_card/1)

    parties = %{
      hashes: %{owner: owner.user_hash, operator: operator.user_hash},
      identities: %{owner: owner, operator: operator}
    }

    vouch(parties, :owner, :operator, Gating.scope(), ts: 1)
    start_supervised!(Tunnels)
    start_supervised!({Gating, debounce: 10})
    :ok = Tunnels.claim(node_key().id, {:operator, operator.user_hash}, {127, 0, 0, 1})
    Gating.recheck()
    refute_received {:refuse, _}

    %{parties: parties}
  end

  test "a revoke stored on the drive closes the operator's tunnel", ctx do
    vouch(ctx.parties, :owner, :operator, Gating.scope(), ts: 2, deleted_flag: true)

    assert_receive {:refuse, :not_vouched}, 1_000
  end

  test "a switch to a unit without the vouch closes the operator's tunnel" do
    switch_default(Unit.internal())

    assert_receive {:refuse, :not_vouched}, 1_000
  end
end
