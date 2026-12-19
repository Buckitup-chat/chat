defmodule Custodian.ReleaseStoreDownTest do
  @moduledoc """
  A store that raises or exits answers 503 `store_unavailable`, never 500.
  Not async: the node key is one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures, only: [allow_node: 1]
  import Chat.Test.RecoveryReleaseFixtures
  import Support.Rewire

  alias Chat.Test.RecoveryChain
  alias ChatSupport.Mocks.Custodian.ExitingHoldingsMock
  alias ChatSupport.Mocks.Custodian.ExitingStoreMock
  alias ChatSupport.Mocks.Custodian.RaisingHoldingsMock
  alias ChatSupport.Mocks.Custodian.RaisingStoreMock
  alias Custodian.KeyStore
  alias Custodian.Release

  rewire(Custodian.Request, [{Custodian.Store, RaisingStoreMock}, as: RaisingStoreRequest])
  rewire(Custodian.Request, [{Custodian.Store, ExitingStoreMock}, as: ExitingStoreRequest])
  rewire(Release, [{Custodian.Request, RaisingStoreRequest}, as: RaisingStoreRelease])
  rewire(Release, [{Custodian.Request, ExitingStoreRequest}, as: ExitingStoreRelease])
  rewire(Release, [{Custodian.Holdings, RaisingHoldingsMock}, as: RaisingHoldingsRelease])
  rewire(Release, [{Custodian.Holdings, ExitingHoldingsMock}, as: ExitingHoldingsRelease])

  setup :allow_node

  setup do
    KeyStore.AdminDb.load_or_create()
    owner = wallet()
    id = secret_id()
    hold_share(id, owner)
    stub_contract(can_decrypt: true)

    %{owner: owner, id: id, request: release_request(owner, id)}
  end

  test "a release answers 503 when spending the nonce raises or exits", ctx do
    for release <- [&RaisingStoreRelease.release/3, &ExitingStoreRelease.release/3] do
      assert {:error, :not_running, :store_unavailable} =
               release.(ctx.request, node_id(), RecoveryChain.rpc_opts())
    end
  end

  test "a holding check answers 503 when the store raises or exits", ctx do
    for holding <- [&RaisingHoldingsRelease.holding/2, &ExitingHoldingsRelease.holding/2] do
      assert {:error, :not_running, :store_unavailable} = holding.(%{"id" => ctx.id}, [])
    end
  end

  test "a release the store could not answer gives its nonce back", ctx do
    assert {:error, :not_running, :store_unavailable} =
             RaisingHoldingsRelease.release(ctx.request, node_id(), RecoveryChain.rpc_opts())

    assert {:ok, %{version: 1}} =
             Release.release(ctx.request, node_id(), RecoveryChain.rpc_opts())
  end

  defp node_id, do: KeyStore.AdminDb.id()
end
