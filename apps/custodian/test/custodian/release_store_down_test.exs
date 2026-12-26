defmodule Custodian.ReleaseStoreDownTest do
  @moduledoc """
  A store that raises or exits answers 503 `store_unavailable`, never 500.
  Not async: the host is one per VM.
  """

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.FailingRepo, only: [failing: 3]
  import Custodian.Test.ReleaseFixtures

  alias Custodian.KeyStore
  alias Custodian.Release
  alias Custodian.Test.Chain

  setup do
    KeyStore.load_or_create()
    owner = wallet()
    id = secret_id()
    hold_share(id, owner)
    stub_contract(can_decrypt: true)

    %{owner: owner, id: id, request: release_request(owner, id)}
  end

  test "a release answers 503 when spending the nonce raises or exits", ctx do
    for how <- [:raise, :exit] do
      assert {:error, :not_running, :store_unavailable} =
               failing(:any, how, fn -> release(ctx.request) end)
    end
  end

  test "a holding check answers 503 when the store raises or exits", ctx do
    for how <- [:raise, :exit] do
      assert {:error, :not_running, :store_unavailable} =
               failing(:any, how, fn -> Release.holding(%{"id" => ctx.id}, []) end)
    end
  end

  test "a release the store could not answer gives its nonce back", ctx do
    assert {:error, :not_running, :store_unavailable} =
             failing(:read, :raise, fn -> release(ctx.request) end)

    assert {:ok, %{version: 1}} =
             release(ctx.request)
  end

  defp release(request), do: Release.release(request, KeyStore.id(), Chain.rpc_opts())
end
