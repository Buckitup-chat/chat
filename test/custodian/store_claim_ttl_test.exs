defmodule Custodian.StoreClaimTtlTest do
  @moduledoc """
  Staged claims live a day, as in the TypeScript node (`dropExpired`).
  Not async: moves the global TimeKeeper clock, and the node key is one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryDepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Chat.Test.RecoveryNodeFixtures, only: [allow_node: 1, fresh_nonce: 0]

  import Chat.Test.RecoveryReleaseFixtures,
    only: [hold_share: 2, rpc_down: 0, secret_id: 0, wallet: 0]

  import Chat.Test.TimeKeeperHelpers

  alias Chat.Recovery.Ecies
  alias Chat.Test.RecoveryChain
  alias Chat.TimeKeeper
  alias Custodian.Deposit
  alias Custodian.Holdings
  alias Custodian.KeyStore
  alias Custodian.Store

  @day 24 * 60 * 60

  setup [:allow_node, :keep_time]

  setup do
    KeyStore.AdminDb.load_or_create()
    %{now: TimeKeeper.now_unix(), id: secret_id(), depositor: wallet()}
  end

  test "a claim older than a day is gone after the next sweep, a younger one stays", ctx do
    stage(ctx.id, ctx.depositor)
    set_time(ctx.now + div(@day, 2))
    younger = secret_id()
    stage(younger, ctx.depositor)

    set_time(ctx.now + @day + 10)
    :ok = Store.sweep_claims()

    refute Store.claims?(ctx.id)
    assert Store.claims?(younger)
  end

  test "a promoted share of the same age stays", ctx do
    hold_share(ctx.id, ctx.depositor)

    set_time(ctx.now + @day + 10)
    :ok = Store.sweep_claims()

    assert %{version: 1} = Store.holding(ctx.id)
  end

  test "a repost of a claim does not extend its life", ctx do
    stage(ctx.id, ctx.depositor)
    set_time(ctx.now + @day - 60)
    stage(ctx.id, ctx.depositor, 2)

    set_time(ctx.now + @day + 10)
    :ok = Store.sweep_claims()

    refute Store.claims?(ctx.id)
  end

  test "after the sweep a new claim for the id can be staged", ctx do
    stage(ctx.id, ctx.depositor)
    set_time(ctx.now + @day + 10)
    :ok = Store.sweep_claims()

    stage(ctx.id, ctx.depositor)

    assert Store.claims?(ctx.id)
  end

  test "a holding check of a swept claim does not ask the chain", ctx do
    stage(ctx.id, ctx.depositor)
    set_time(ctx.now + @day + 10)
    :ok = Store.sweep_claims()

    RecoveryChain.stub_answers(fn _ -> rpc_down() end)

    assert {:ok, nil} = Holdings.held(ctx.id, RecoveryChain.rpc_opts())
  end

  test "an accepted deposit sweeps the expired claims", ctx do
    stage(ctx.id, ctx.depositor)
    set_time(ctx.now + @day + 10)
    other = secret_id()
    stub_secret(owner: nil)

    assert {:ok, %{staged: true}} =
             ctx.depositor
             |> deposit_request(other)
             |> Deposit.deposit(KeyStore.AdminDb.id(), RecoveryChain.rpc_opts())

    refute Store.claims?(ctx.id)
    assert Store.claims?(other)
  end

  defp stage(secret_id, depositor, version \\ 1) do
    share_ecies = Ecies.encrypt("the-share", KeyStore.AdminDb.public_key())
    :ok = Store.stage(secret_id, version, share_ecies, depositor.address, fresh_nonce())
  end
end
