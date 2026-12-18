defmodule Custodian.DepositStoreDownTest do
  @moduledoc """
  A deposit the store cannot write answers 503 and does not spend its nonce.
  Not async: the node key is one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryDepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Chat.Test.RecoveryNodeFixtures, only: [allow_node: 1]
  import Chat.Test.RecoveryReleaseFixtures, only: [secret_id: 0, wallet: 0]
  import Support.Rewire

  alias Chat.Test.RecoveryChain
  alias ChatSupport.Mocks.Custodian.ShareInsertFailsUnitMock
  alias ChatSupport.Mocks.Custodian.WriteDownStoreMock
  alias Custodian.Deposit
  alias Custodian.KeyStore
  alias Custodian.Store

  rewire(Deposit, [{Custodian.Store, WriteDownStoreMock}, as: WriteDownDeposit])
  rewire(Store, [{Chat.Storage.Unit, ShareInsertFailsUnitMock}, as: InsertFailsStore])
  rewire(Deposit, [{Custodian.Store, InsertFailsStore}, as: InsertFailsDeposit])

  setup :allow_node

  setup do
    KeyStore.AdminDb.load_or_create()
    %{owner: wallet(), id: secret_id()}
  end

  for {name, owner?} <- [{"an owned share", true}, {"a staged claim", false}] do
    @owner? owner?
    test "#{name} the store cannot write is 503, and the same request is taken later", ctx do
      stub_secret(owner: if(@owner?, do: ctx.owner))
      request = deposit_request(ctx.owner, ctx.id)

      assert {:error, :not_running, :store_unavailable} =
               WriteDownDeposit.deposit(request, KeyStore.AdminDb.id(), RecoveryChain.rpc_opts())

      assert {:ok, %{ok: true}} =
               Deposit.deposit(request, KeyStore.AdminDb.id(), RecoveryChain.rpc_opts())

      assert if(@owner?, do: Store.holding(ctx.id), else: Store.claims?(ctx.id))
    end
  end

  for {name, owner?} <- [{"an owned share", true}, {"a staged claim", false}] do
    @owner? owner?
    test "#{name} whose insert loses the connection keeps the nonce unspent", ctx do
      stub_secret(owner: if(@owner?, do: ctx.owner))
      request = deposit_request(ctx.owner, ctx.id)

      assert {:error, :not_running, :store_unavailable} =
               InsertFailsDeposit.deposit(
                 request,
                 KeyStore.AdminDb.id(),
                 RecoveryChain.rpc_opts()
               )

      refute Store.holding(ctx.id)
      refute Store.claims?(ctx.id)

      assert {:ok, %{ok: true}} =
               Deposit.deposit(request, KeyStore.AdminDb.id(), RecoveryChain.rpc_opts())
    end
  end
end
