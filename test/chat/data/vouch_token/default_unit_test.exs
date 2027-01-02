defmodule Chat.Data.VouchToken.DefaultUnitTest do
  @moduledoc """
  Vouches while a drive (`unit_a`) is the Default. Nothing replicates between the
  units here: what a check sees, it sees on the drive.

  Not async: the Default unit is one per VM.
  """

  use Chat.Test.PgPairCase, mode: :sandbox, async: false

  import Chat.Test.DefaultUnitFixtures
  import Chat.Test.ReviewFixtures, only: [sign_with_key: 2]
  import Chat.Test.SandboxIngestHelpers, only: [ingest_vouch!: 4, ingest_vouch_revoke!: 4]
  import Chat.Test.VouchChainFixtures
  import Phoenix.ConnTest, only: [build_conn: 0]

  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.VouchToken.Changes
  alias Chat.NetworkSynchronization.Electric.ShapeWriter
  alias Chat.Repo
  alias Chat.Storage.Unit

  @scope "device.BK-001.storage.write"

  setup :beside_internal

  setup %{unit_a: unit} do
    switch_default(unit)
  end

  setup :vouch_parties

  test "a synced vouch and its revoke count at once and are stored on the drive", ctx do
    sync_vouch(ctx, 1, false)
    assert {:ok, 1} == distance(ctx, :owner, :alice, @scope)

    sync_vouch(ctx, 2, true)
    assert :unreachable == distance(ctx, :owner, :alice, @scope)

    assert [%{owner_timestamp: 2, deleted_flag: true}] = UnitARepo.all(VouchToken)
    assert [] == Repo.all(VouchToken)
  end

  test "an ingested vouch and its revoke count at once", ctx do
    ingest_vouch!(build_conn(), ctx.identities.owner, ctx.hashes.alice, @scope)
    assert {:ok, 1} == distance(ctx, :owner, :alice, @scope)

    ingest_vouch_revoke!(build_conn(), ctx.identities.owner, ctx.hashes.alice, @scope)
    assert :unreachable == distance(ctx, :owner, :alice, @scope)
    assert [] == Repo.all(VouchToken)
  end

  test "the checks go by the vouches of the new Default after a switch", ctx do
    vouch(ctx, :owner, :alice, @scope)

    switch_default(Unit.internal())

    assert :unreachable == distance(ctx, :owner, :alice, @scope)
  end

  describe "a written vouch is told to" do
    test "those who follow every vouch, by ingest and by sync", ctx do
      alice = ctx.hashes.alice
      Changes.subscribe()

      ingest_vouch!(build_conn(), ctx.identities.owner, alice, @scope)
      assert_receive {:vouch_written, ^alice}

      sync_vouch(ctx, System.os_time(:millisecond) + 1, true)
      assert_receive {:vouch_written, ^alice}
    end

    test "those who follow its subject, and not another one", ctx do
      bob = ctx.hashes.bob
      Changes.subscribe(bob)

      vouch(ctx, :owner, :alice, @scope)
      vouch(ctx, :owner, :bob, @scope)

      assert_receive {:vouch_written, ^bob}
      refute_received {:vouch_written, _}
    end
  end

  # Helpers

  defp sync_vouch(ctx, timestamp, deleted?) do
    vouch =
      %VouchToken{
        kind: @scope,
        issuer_hash: ctx.hashes.owner,
        subject_hash: ctx.hashes.alice,
        owner_timestamp: timestamp,
        deleted_flag: deleted?
      }
      |> sign_with_key(ctx.identities.owner.sign_skey)

    {:ok, _} = ShapeWriter.write(:vouch_token, :insert, vouch)
  end
end
