defmodule Custodian.ApartFromChatTest do
  @moduledoc """
  A node whose host has no chat: its key in its own CubDB, its owner known by
  the `user_hash` alone. Not async: the node, its key and the host are one per VM.
  """

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.NodeFixtures
  import ExUnit.CaptureLog

  alias Custodian.Api
  alias Custodian.Endorsement
  alias Custodian.KeyStore.CubDb
  alias Custodian.Store

  @depositor "0x" <> String.duplicate("0c", 20)

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    start_supervised!({CubDb, data_dir: dir})
    owner = create_account()
    configure_host(key_store: CubDb)
    own_by_hash(owner)
    {:ok, draft} = Endorsement.draft()

    %{draft: draft, owner: owner}
  end

  test "the owner's endorsement is in force", %{draft: draft, owner: owner} do
    refute Endorsement.in_force?()

    assert :ok = owner |> endorsement(draft) |> with_key_of(owner) |> Endorsement.accept()
    assert Endorsement.in_force?()
  end

  test "only the owner's key is taken, before any endorsement too", ctx do
    stranger = create_account()
    posing = endorsement(stranger, ctx.draft, %{operator: ctx.owner.user_hash})

    for posted <- [
          stranger |> endorsement(ctx.draft) |> with_key_of(stranger),
          with_key_of(posing, stranger),
          endorsement(ctx.owner, ctx.draft),
          ctx.owner |> endorsement(ctx.draft) |> Map.put("owner_sign_pkey", "not base64")
        ] do
      assert {:error, :not_owner} = Endorsement.accept(posted)
      assert CubDb.endorsement() == nil
    end
  end

  test "a host that knows its owner's key ignores a posted one", ctx do
    owner = create_owner()
    stranger = create_account()
    posted = owner |> endorsement(ctx.draft) |> with_key_of(stranger)

    assert :ok = Endorsement.accept(posted)
  end

  test "another owner takes the node over with its key", ctx do
    :ok = ctx.owner |> endorsement(ctx.draft) |> with_key_of(ctx.owner) |> Endorsement.accept()
    next = create_account()
    own_by_hash(next)
    refute Endorsement.in_force?()

    assert :ok =
             next
             |> endorsement(ctx.draft, %{issued_at: 1_791_200_001})
             |> with_key_of(next)
             |> Endorsement.accept()

    assert Endorsement.in_force?()
    assert ctx.draft.id == CubDb.id()
  end

  defp with_key_of(endorsement, account),
    do: Map.put(endorsement, "owner_sign_pkey", Base.encode64(account.sign_pkey))

  defp own_by_hash(%{user_hash: user_hash}),
    do: configure_host(owner: fn -> %{user_hash: user_hash} end)

  describe "a new key store with shares made for another key" do
    setup %{tmp_dir: dir} do
      stop_supervised!(CubDb)
      start_supervised!({CubDb, data_dir: Path.join(dir, "new")})
      :ok = Store.stage("0x" <> String.duplicate("ab", 32), 1, "ecies", @depositor, fresh_nonce())
    end

    test "answers the draft and an endorsement as unusable, and makes no key", ctx do
      posted = ctx.owner |> endorsement(ctx.draft) |> with_key_of(ctx.owner)

      log =
        capture_log(fn ->
          assert {:error, :not_running, :store_unusable} = Custodian.call(:draft)
          assert {:error, :not_running, :store_unusable} = Custodian.call(:endorse, posted)
          assert {:error, :not_running, :store_unusable} = Custodian.call(:info)
        end)

      assert log =~ "shares made for another key"
      assert_raise RuntimeError, ~r/no key/, fn -> CubDb.id() end
    end

    test "keeps the node down" do
      capture_log(fn ->
        start_supervised!(Api)
        await_node()
      end)

      assert Api.store_unusable?()
      assert Api.identity() == :error
    end
  end

  test "asks its store again until chat's migrations have run" do
    set_store_format(0)
    start_supervised!({Api, retry_after: 5, max_backoff: 20})
    await_node()
    assert :error == Api.identity()

    set_store_format(1)
    # Longer than the backoff's longest delay
    Process.sleep(50)
    await_node()

    assert {:ok, %{id: CubDb.id()}} == Api.identity()
  end
end
