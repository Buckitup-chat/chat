defmodule Custodian.DepositStoreDownTest do
  @moduledoc """
  A deposit the store cannot write answers 503 and does not spend its nonce.
  Not async: the host is one per VM.
  """

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.DepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Custodian.Test.FailingRepo, only: [failing: 3]
  import Custodian.Test.ReleaseFixtures, only: [secret_id: 0, wallet: 0]

  alias Custodian.Deposit
  alias Custodian.KeyStore
  alias Custodian.Store
  alias Custodian.Test.Chain

  setup do
    KeyStore.load_or_create()
    %{owner: wallet(), id: secret_id()}
  end

  for {name, owner?} <- [{"an owned share", true}, {"a staged claim", false}] do
    @owner? owner?
    test "#{name} the store cannot write is 503, and the same request is taken later", ctx do
      stub_secret(owner: if(@owner?, do: ctx.owner))
      request = deposit_request(ctx.owner, ctx.id)

      assert {:error, :not_running, :store_unavailable} =
               failing(:transaction, :raise, fn -> deposit(request) end)

      assert {:ok, %{ok: true}} =
               deposit(request)

      assert if(@owner?, do: Store.holding(ctx.id), else: Store.claims?(ctx.id))
    end
  end

  for {name, owner?} <- [{"an owned share", true}, {"a staged claim", false}] do
    @owner? owner?
    test "#{name} whose insert loses the connection keeps the nonce unspent", ctx do
      stub_secret(owner: if(@owner?, do: ctx.owner))
      request = deposit_request(ctx.owner, ctx.id)

      assert {:error, :not_running, :store_unavailable} =
               failing(:insert, :raise, fn -> deposit(request) end)

      refute Store.holding(ctx.id)
      refute Store.claims?(ctx.id)

      assert {:ok, %{ok: true}} =
               deposit(request)
    end
  end

  defp deposit(request), do: Deposit.deposit(request, KeyStore.id(), Chain.rpc_opts())
end
