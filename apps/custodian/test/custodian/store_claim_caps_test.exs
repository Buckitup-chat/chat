defmodule Custodian.StoreClaimCapsTest do
  @moduledoc """
  The caps on staged claims, as the TypeScript node's (`auth.test.ts:238-285`):
  the overflow is refused and costs the flood, never the owner's claim staged
  before it. Not async: moves the host's clock.
  """

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.NodeFixtures, only: [fresh_nonce: 0]
  alias Custodian.Host
  alias Custodian.KeyStore
  alias Custodian.Store
  alias Custodian.Store.Share

  @owner "0x" <> String.duplicate("0c", 20)
  @day 24 * 60 * 60

  setup do
    :ok = KeyStore.load_or_create()

    %{id: secret_id(0)}
  end

  test "caps one id, and the owner's claim staged first survives the flood", ctx do
    :ok = stage(ctx.id, "mine", @owner)
    for i <- 1..7, do: :ok = stage(ctx.id, "squat", claimant(i))

    assert {:error, :too_many_claims} = stage(ctx.id, "squat", claimant(8))
    assert :ok = stage(ctx.id, "mine-again", @owner)

    assert 8 == staged_count(ctx.id)
    assert :ok = Store.promote(ctx.id, @owner)
    assert %Share{share_ecies: "mine-again"} = Store.holding(ctx.id)
  end

  test "caps the node, and the owner's claim staged first survives the flood", ctx do
    :ok = stage(ctx.id, "mine", @owner)
    flood(1..511, &{secret_id(&1), claimant(&1)})

    assert {:error, :too_many_claims} = stage(secret_id(512), "x", claimant(512))
    assert :ok = stage(ctx.id, "squat", claimant(513))

    assert :ok = Store.promote(ctx.id, @owner)
    assert %Share{share_ecies: "mine"} = Store.holding(ctx.id)
  end

  test "charges a single-signer flood to that signer, not to the next deposit", ctx do
    flood(1..64, &{secret_id(&1), @owner})

    assert {:error, :too_many_claims} = stage(secret_id(65), "x", @owner)
    assert :ok = stage(ctx.id, "mine", claimant(1))
  end

  test "a repost does not restart the wait, and claims past it make room again", ctx do
    now = Host.now_unix()
    :ok = stage(ctx.id, "first", @owner)
    for i <- 1..7, do: :ok = stage(ctx.id, "squat", claimant(i))

    set_time(now + @day - 60)
    :ok = stage(ctx.id, "second", @owner)

    set_time(now + @day + 10)
    assert :ok = stage(ctx.id, "fresh", claimant(9))

    assert 1 == staged_count(ctx.id)
  end

  # Helpers

  defp stage(secret_id, share, depositor),
    do: Store.stage(secret_id, 1, share, depositor, fresh_nonce())

  # Claims staged straight into the table, one per `{secret_id, depositor}`
  defp flood(range, pair) do
    inserted_at = Host.now()
    node_id = KeyStore.id()

    rows =
      for i <- range do
        {secret_id, depositor} = pair.(i)

        %{
          secret_id: secret_id,
          state: :staged,
          depositor: depositor,
          version: 1,
          share_ecies: "x",
          inserted_at: inserted_at,
          node_id: node_id
        }
      end

    Repo.insert_all(Share, rows)
  end

  defp staged_count(secret_id),
    do: Share |> where(secret_id: ^secret_id, state: :staged) |> Repo.aggregate(:count)

  defp secret_id(i), do: "0x" <> String.pad_leading(hex(i), 64, "0")
  defp claimant(i), do: "0x" <> String.pad_leading(hex(i), 40, "a")
  defp hex(i), do: i |> Integer.to_string(16) |> String.downcase()
end
