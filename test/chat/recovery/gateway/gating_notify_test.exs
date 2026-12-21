defmodule Chat.Recovery.Gateway.GatingNotifyTest do
  @moduledoc """
  A vouch token row committed to the database reaches the gateway's re-check.

  The rows are committed outside the sandbox, or Postgres would not deliver
  their `NOTIFY`, and deleted by hand. Not async: the device owner and the
  registries are one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryGatewayFixtures, only: [node_key: 0]
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0, create_owner: 0]
  import Chat.Test.ReviewFixtures, only: [sign_with_key: 2]
  import Chat.Test.VouchChainFixtures, only: [vouch: 5]
  import Ecto.Query, only: [from: 2]

  alias Chat.AdminDb
  alias Chat.Data.Schemas.UserCard
  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.User
  alias Chat.Recovery.Gateway.Gating
  alias Chat.Recovery.Gateway.Tunnels
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    owner = create_owner()
    operator = create_account()
    hashes = %{owner: owner.user_hash, operator: operator.user_hash}

    on_exit(fn ->
      CubDB.delete(AdminDb.db(), :pq_admin)
      Sandbox.unboxed_run(Repo, fn -> delete_committed(owner, operator) end)
    end)

    commit(fn -> Enum.each([owner, operator], &insert_card/1) end)

    %{hashes: hashes, identities: %{owner: owner, operator: operator}}
  end

  # Not through `ShapeWriter`: nothing but the row is to be deleted after
  defp insert_card(identity) do
    identity
    |> User.extract_pq_card()
    |> sign_with_key(identity.sign_skey)
    |> Repo.insert!()
  end

  defp delete_committed(owner, operator) do
    hashes = [owner.user_hash, operator.user_hash]
    Repo.delete_all(from(v in VouchToken, where: v.issuer_hash in ^hashes))
    Repo.delete_all(from(c in UserCard, where: c.user_hash in ^hashes))
  end

  test "a revocation committed to the table closes the operator's tunnel", ctx do
    commit_vouch(ctx, ts: 1)
    start_supervised!(Tunnels)
    start_supervised!({Gating, debounce: 10})
    :ok = Tunnels.claim(node_key().id, {:operator, ctx.hashes.operator}, {127, 0, 0, 1})
    Gating.recheck()
    refute_received {:refuse, _}

    commit_vouch(ctx, ts: 2, deleted_flag: true)

    assert_receive {:refuse, :not_vouched}, 2_000
  end

  defp commit_vouch(ctx, opts),
    do: commit(fn -> vouch(ctx, :owner, :operator, Gating.scope(), opts) end)

  # In a process of its own: the test's is the sandbox's owner
  defp commit(fun) do
    fn -> Sandbox.unboxed_run(Repo, fun) end
    |> Task.async()
    |> Task.await()
  end
end
