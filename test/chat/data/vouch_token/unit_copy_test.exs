defmodule Chat.Data.VouchToken.UnitCopyTest do
  @moduledoc """
  Vouches as `Link.bootstrap/1` copies them between a drive (`unit_a`) and another
  unit, when a drive is attached or a backup restored.

  Not async: the Default unit is one per VM.
  """

  use Chat.Test.PgPairCase, mode: :committed, async: false

  import Chat.Storage.Link, only: [~>: 2]
  import Chat.Test.DefaultUnitFixtures
  import Chat.Test.VouchChainFixtures

  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.VouchToken.Changes
  alias Chat.Storage.Link

  @moduletag :capture_log

  @scope "device.BK-001.storage.write"

  setup :beside_internal

  # The same accounts on both units
  setup %{unit_a: a, unit_b: b} do
    switch_default(a)
    {:ok, parties} = vouch_parties(%{})
    :ok = Link.bootstrap(a ~> b)

    parties
  end

  test "a revoke made while the drive was away replaces its older grant", ctx do
    vouch_on(ctx.unit_a, ctx, ts: 1)
    vouch_on(ctx.unit_b, ctx, ts: 2, deleted_flag: true)

    :ok = Link.bootstrap(ctx.unit_b ~> ctx.unit_a)

    switch_default(ctx.unit_a)
    assert :unreachable == distance(ctx, :owner, :alice, @scope)
  end

  test "an older grant does not replace a newer revoke", ctx do
    vouch_on(ctx.unit_a, ctx, ts: 2, deleted_flag: true)
    vouch_on(ctx.unit_b, ctx, ts: 1)

    :ok = Link.bootstrap(ctx.unit_b ~> ctx.unit_a)

    assert [%{owner_timestamp: 2, deleted_flag: true}] = UnitARepo.all(VouchToken)
  end

  test "a vouch the drive lacks is copied, and told once", ctx do
    vouch_on(ctx.unit_b, ctx, ts: 1)
    Changes.subscribe(ctx.hashes.bob)

    :ok = Link.bootstrap(ctx.unit_b ~> ctx.unit_a)
    assert [%{owner_timestamp: 1}] = UnitARepo.all(VouchToken)
    assert_receive {:vouch_written, :many}

    :ok = Link.bootstrap(ctx.unit_b ~> ctx.unit_a)
    refute_receive {:vouch_written, _}, 20
  end

  defp vouch_on(unit, ctx, opts) do
    switch_default(unit)
    vouch(ctx, :owner, :alice, @scope, opts)
  end
end
