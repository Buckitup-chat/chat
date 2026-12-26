defmodule Custodian.StoreClaimTtlTest do
  @moduledoc """
  Staged claims live a day, as in the TypeScript node (`dropExpired`).
  Not async: moves the host's clock, and the host is one per VM.
  """

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.DepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Custodian.Test.NodeFixtures, only: [fresh_nonce: 0]

  import Custodian.Test.ReleaseFixtures,
    only: [hold_share: 2, rpc_down: 0, secret_id: 0, wallet: 0]

  alias Custodian.Deposit
  alias Custodian.Holdings
  alias Custodian.Host
  alias Custodian.KeyStore
  alias Custodian.Store
  alias Custodian.Test.Chain
  alias RecoveryCore.Ecies

  @day 24 * 60 * 60

  setup do
    KeyStore.load_or_create()
    %{now: Host.now_unix(), id: secret_id(), depositor: wallet()}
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

    Chain.stub_answers(fn _ -> rpc_down() end)

    assert {:ok, nil} = Holdings.held(ctx.id, Chain.rpc_opts())
  end

  test "an accepted deposit sweeps the expired claims", ctx do
    stage(ctx.id, ctx.depositor)
    set_time(ctx.now + @day + 10)
    other = secret_id()
    stub_secret(owner: nil)

    assert {:ok, %{staged: true}} =
             ctx.depositor
             |> deposit_request(other)
             |> Deposit.deposit(KeyStore.id(), Chain.rpc_opts())

    refute Store.claims?(ctx.id)
    assert Store.claims?(other)
  end

  defp stage(secret_id, depositor, version \\ 1) do
    share_ecies = Ecies.encrypt("the-share", KeyStore.public_key())
    :ok = Store.stage(secret_id, version, share_ecies, depositor.address, fresh_nonce())
  end
end
