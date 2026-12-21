defmodule Custodian.OwnProcessTest do
  @moduledoc """
  A node in its own process: its key in its own CubDB, its owner pinned by its
  first endorsement. Not async: the node, its key and the config are one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Support.RetryHelper, only: [retry_until: 2]

  alias Chat.AdminDb
  alias Custodian.Api
  alias Custodian.Endorsement
  alias Custodian.KeyStore.CubDb
  alias Custodian.Owner
  alias Custodian.OwnProcess

  @moduletag :tmp_dir

  setup :allow_node

  setup %{tmp_dir: dir} do
    start_supervised!({CubDb, data_dir: dir})
    configure_node(%{node_mode: :process, node_dir: dir})
    {:ok, draft} = Endorsement.draft()

    %{draft: draft, owner: create_account("Owner")}
  end

  test "the key is the node's own, not in AdminDB", %{draft: draft} do
    assert draft.id == CubDb.id()
    assert AdminDb.get(:recovery_node_key) == nil
  end

  test "the first endorsement pins its owner", %{draft: draft, owner: owner} do
    refute Endorsement.in_force?()

    assert :ok = owner |> endorsement(draft) |> posted_by(owner) |> Endorsement.accept()
    assert Endorsement.in_force?()
    assert %{user_hash: owner.user_hash, sign_pkey: owner.sign_pkey} == CubDb.owner()
  end

  test "a posted owner counts only before one is pinned", %{draft: draft, owner: owner} do
    :ok = owner |> endorsement(draft) |> posted_by(owner) |> Endorsement.accept()
    stranger = create_account("Stranger")
    newer = %{issued_at: 1_791_200_001}

    assert {:error, :not_owner} =
             stranger |> endorsement(draft, newer) |> posted_by(stranger) |> Endorsement.accept()

    assert Owner.owner?(owner.user_hash)
    assert :ok = owner |> endorsement(draft, newer) |> Endorsement.accept()
  end

  test "with no owner posted or pinned, nothing is accepted", %{draft: draft, owner: owner} do
    assert {:error, :not_owner} = owner |> endorsement(draft) |> Endorsement.accept()
    assert CubDb.owner() == nil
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

  defp posted_by(endorsement, account),
    do:
      Map.put(
        endorsement,
        "owner",
        account |> Map.take([:user_hash, :sign_pkey]) |> Owner.to_posted()
      )
end
