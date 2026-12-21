defmodule Custodian.OwnProcessTest do
  @moduledoc """
  A node in its own process: its key in its own CubDB, its owner named by its
  configuration. Not async: the node, its key and the config are one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import ExUnit.CaptureLog
  import Support.RetryHelper, only: [retry_until: 2]

  alias Chat.AdminDb
  alias Custodian.Api
  alias Custodian.Endorsement
  alias Custodian.KeyStore.CubDb
  alias Custodian.Local
  alias Custodian.OwnProcess
  alias Custodian.Store

  @depositor "0x" <> String.duplicate("0c", 20)

  @moduletag :tmp_dir

  setup :allow_node

  setup %{tmp_dir: dir} do
    start_supervised!({CubDb, data_dir: dir})
    owner = create_account("Owner")
    configure_node(%{node_mode: :process, node_dir: dir, node_owner: owner.user_hash})
    {:ok, draft} = Endorsement.draft()

    %{draft: draft, owner: owner}
  end

  test "the key is the node's own, not in AdminDB", %{draft: draft} do
    assert draft.id == CubDb.id()
    assert AdminDb.get(:recovery_node_key) == nil
  end

  test "the configured owner's endorsement is in force", %{draft: draft, owner: owner} do
    refute Endorsement.in_force?()

    assert :ok = owner |> endorsement(draft) |> with_key_of(owner) |> Endorsement.accept()
    assert Endorsement.in_force?()
  end

  test "only the configured owner's key is taken, before any endorsement too", ctx do
    stranger = create_account("Stranger")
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

  test "another configured owner takes the node over with its key", ctx do
    :ok = ctx.owner |> endorsement(ctx.draft) |> with_key_of(ctx.owner) |> Endorsement.accept()
    next = create_account("Next")
    configure_node(%{node_owner: next.user_hash})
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
          assert {:error, :not_running, :store_unusable} = Local.call(:draft, %{})
          assert {:error, :not_running, :store_unusable} = Local.call(:endorse, posted)
          assert {:error, :not_running, :store_unusable} = Local.call(:info, %{})
        end)

      assert log =~ "shares made for another key"
      assert_raise RuntimeError, ~r/no key/, fn -> CubDb.id() end
    end

    test "keeps the node down" do
      capture_log(fn ->
        start_supervised!(Api)
        :sys.get_state(Api)
      end)

      assert Api.store_unusable?()
      assert Api.identity() == :error
    end
  end

  # Chat migrates the store and tells only its own VM
  test "the node asks its store again until chat's migrations have run" do
    set_store_format(0)
    start_supervised!({Api, retry_after: 5, max_backoff: 20})
    refute match?({:ok, _}, Api.identity())

    set_store_format(1)

    retry_until(500, fn -> assert {:ok, _identity} = Api.identity() end)
    assert {:ok, %{id: CubDb.id()}} == Api.identity()
  end

  test "refuses to run with distributed Erlang" do
    assert :ok = OwnProcess.check_not_distributed!()
    assert :ok = OwnProcess.check_not_distributed!(fn -> false end)

    assert_raise RuntimeError, ~r/without distributed Erlang/, fn ->
      OwnProcess.check_not_distributed!(fn -> true end)
    end
  end
end
