defmodule Chat.Recovery.Node.KeyLostTest do
  @moduledoc """
  A device that lost AdminDB and kept Postgres: its node gets a new key, and the
  shares of the old one are not its holdings. Not async: the node is one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Custodian.Test.ReleaseFixtures, only: [hold_share: 2, secret_id: 0, wallet: 0]

  alias Chat.AdminDb
  alias Chat.Recovery.Node.KeyStore

  setup :allow_node

  setup do
    :ok = KeyStore.load_or_create()
    old_id = KeyStore.id()
    id = secret_id()
    hold_share(id, wallet())
    CubDB.delete(AdminDb.db(), :recovery_node_key)

    start_supervised!(Custodian.Supervisor)
    await_node()

    %{id: id, old_id: old_id}
  end

  test "the node does not count or report the old shares, and takes new ones", ctx do
    assert {:ok, %{secrets: 0, nodeId: node_id}} = Custodian.call(:health)
    refute node_id == ctx.old_id
    assert {:error, :refused, :not_held} = Custodian.call(:holding, %{"id" => ctx.id})

    hold_share(ctx.id, wallet())
    assert {:ok, %{version: 1}} = Custodian.call(:holding, %{"id" => ctx.id})
    assert {:ok, %{secrets: 1}} = Custodian.call(:health)
  end
end
