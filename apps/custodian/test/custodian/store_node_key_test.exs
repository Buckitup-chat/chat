defmodule Custodian.StoreNodeKeyTest do
  @moduledoc """
  A share belongs to the node key it was made for: a node that lost its key
  (`pq_recovery_services` § The rule) keeps the older shares, and holds none of
  them. Not async: the node and its key are one per VM.
  """

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.DepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Custodian.Test.NodeFixtures
  import Custodian.Test.ReleaseFixtures

  alias Custodian.Deposit
  alias Custodian.KeyStore
  alias Custodian.Release
  alias Custodian.Store
  alias Custodian.Store.Share
  alias Custodian.Test.Chain
  alias Custodian.Test.MemoryKeyStore
  alias RecoveryCore.Ecies

  # Loaded by `test_helper.exs`
  @node_id_migration Chat.Repo.Migrations.AddNodeIdToRecoveryNodeShares

  setup do
    :ok = KeyStore.load_or_create()

    %{id: secret_id(), owner: wallet()}
  end

  describe "a node whose key was lost" do
    setup ctx do
      hold_share(ctx.id, ctx.owner, "old-share", 5)
      lose_key()
    end

    test "neither holds nor counts the shares of the old key, and keeps them", ctx do
      stub_contract(can_decrypt: true, owner: ctx.owner)

      assert {:error, :refused, :not_held} = Release.holding(%{"id" => ctx.id}, [])
      assert {:error, :refused, :not_held} = release(ctx.owner, ctx.id)
      assert 0 == Store.holdings_count()
      assert [%Share{version: 5}] = Repo.all(Share)
    end

    test "takes a new deposit, of a lower version too, beside the old share", ctx do
      stub_secret(owner: ctx.owner)

      assert {:ok, %{staged: false}} = deposit(ctx.owner, ctx.id)

      assert {:ok, %{version: 1}} = Release.holding(%{"id" => ctx.id}, [])
      assert {:ok, answer} = release(ctx.owner, ctx.id)
      assert {:ok, "the-share"} = open_release(answer.share_ecies, ctx.owner)
      assert 1 == Store.holdings_count()
      assert [1, 5] == from(s in Share, select: s.version, order_by: s.version) |> Repo.all()
    end

    test "takes a claim while the chain does not show the secret yet", ctx do
      stub_secret(owner: nil)

      assert {:ok, %{staged: true}} = deposit(ctx.owner, ctx.id)
    end
  end

  test "claims staged for a lost key are not promoted and fill no cap", ctx do
    for _ <- 1..8, do: stage_share(ctx.id, wallet())
    stage_share(secret_id(), ctx.owner)
    lose_key()

    refute Store.claims?(ctx.id)
    assert {:error, :no_claim} = Store.promote(ctx.id, ctx.owner.address)
    assert :ok = stage_share(ctx.id, ctx.owner)
    assert 10 == Repo.aggregate(Share, :count)
  end

  test "a key that comes back holds its shares again", ctx do
    old_key = MemoryKeyStore.private_key()
    hold_share(ctx.id, ctx.owner)
    lose_key()
    assert nil == Store.holding(ctx.id)

    MemoryKeyStore.put_key(old_key)
    assert %Share{version: 1} = Store.holding(ctx.id)
  end

  describe "after the upgrade" do
    test "a node that kept its key holds its shares, and none of a lost key", ctx do
      migrate_node_id(:down)
      other_id = secret_id()
      insert_share(ctx.id, share_for(KeyStore.public_key()), ctx.owner.address)
      insert_share(other_id, share_for(other_public_key()), ctx.owner.address)

      migrate_node_id(:up)
      start_supervised!(Custodian.Supervisor)
      await_node()

      assert {:ok, %{secrets: 1}} = Custodian.call(:health)
      assert {:ok, %{version: 1}} = Custodian.call(:holding, %{"id" => ctx.id})
      assert {:error, :refused, :not_held} = Custodian.call(:holding, %{"id" => other_id})
      assert 2 == Repo.aggregate(Share, :count)
    end

    test "a share left unnamed is tried again at the next start", ctx do
      old_key = MemoryKeyStore.private_key()
      insert_share(ctx.id, share_for(KeyStore.public_key()), ctx.owner.address)
      lose_key()
      :ok = Store.label_shares()
      assert [%Share{node_id: ""}] = Repo.all(Share)

      MemoryKeyStore.put_key(old_key)
      :ok = Store.label_shares()
      assert %Share{version: 1} = Store.holding(ctx.id)
    end
  end

  # Helpers

  defp lose_key do
    MemoryKeyStore.forget_key()
    :ok = KeyStore.load_or_create()
  end

  defp deposit(owner, id),
    do: owner |> deposit_request(id) |> Deposit.deposit(KeyStore.id(), Chain.rpc_opts())

  defp release(owner, id),
    do: owner |> release_request(id) |> Release.release(KeyStore.id(), Chain.rpc_opts())

  defp share_for(public_key), do: Ecies.encrypt("the-share", public_key)
  defp other_public_key, do: KeyStore.Key.generate() |> KeyStore.Key.public_key()

  # Without the lock, which would hold the sandbox's one connection
  defp migrate_node_id(direction),
    do:
      apply(Ecto.Migrator, direction, [
        Repo,
        20_261_231_100_000,
        @node_id_migration,
        [log: false, migration_lock: false]
      ])
end
