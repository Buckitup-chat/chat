defmodule Custodian.EndorsementTest do
  @moduledoc "Not async: the node, its key and the owner are one per VM."

  use ExUnit.Case, async: false

  import Chat.Test.RecoveryNodeFixtures

  alias Chat.TimeKeeper
  alias Custodian.Endorsement
  alias Custodian.KeyStore

  setup :allow_node

  setup do
    {:ok, draft} = Endorsement.draft()

    %{owner: create_owner(), draft: draft}
  end

  test "the draft names this node's own key and deployment", %{draft: draft} do
    assert draft.id == KeyStore.AdminDb.id()
    assert draft.chain == "eip155:11155111"
    assert draft.contract == "0x45907bd5636ccece1819fcd6433dec71c78f3bb3"
    assert "0x0" <> _ = draft.node_pubkey
    # Chat adds them, see `Custodian.call/2`
    refute Map.has_key?(draft, :url_candidates)
    assert draft.current == nil
  end

  test "stores the owner's endorsement, then a newer one", %{owner: owner, draft: draft} do
    refute Endorsement.in_force?()

    assert :ok = owner |> endorsement(draft) |> Endorsement.accept()
    assert Endorsement.in_force?()

    newer = %{
      urls: ["https://gateway.example/recovery/via/#{draft.id}"],
      issued_at: 1_791_200_001
    }

    assert :ok = owner |> endorsement(draft, newer) |> Endorsement.accept()
    assert {:ok, %{current: ^newer}} = current(newer)
  end

  defp current(fields) do
    {:ok, draft} = Endorsement.draft()
    {:ok, Map.update!(draft, :current, &Map.take(&1, Map.keys(fields)))}
  end

  describe "refuses and keeps the stored one:" do
    setup %{owner: owner, draft: draft} do
      :ok = owner |> endorsement(draft) |> Endorsement.accept()

      %{stored: KeyStore.AdminDb.endorsement(), newer: %{issued_at: 1_791_200_001}}
    end

    test "signed by another account", ctx do
      stranger = create_account("Stranger")
      as_owner = Map.put(stranger, :user_hash, ctx.owner.user_hash)

      assert {:error, :not_owner} ==
               stranger |> endorsement(ctx.draft, ctx.newer) |> Endorsement.accept()

      assert {:error, :bad_signature} ==
               as_owner |> endorsement(ctx.draft, ctx.newer) |> Endorsement.accept()

      assert ctx.stored == KeyStore.AdminDb.endorsement()
    end

    test "signed for another node's id, chain or contract, or other fields", ctx do
      for signed <- [
            %{id: "n_" <> String.duplicate("0", 32)},
            %{chain: "eip155:1"},
            %{contract: "0x" <> String.duplicate("ab", 20)},
            %{urls: ["https://other.example/recovery/node"]},
            %{issued_at: 1_791_200_002}
          ] do
        body = endorsement(ctx.owner, ctx.draft, ctx.newer, signed)

        assert {:error, :bad_signature} == Endorsement.accept(body)
        assert ctx.stored == KeyStore.AdminDb.endorsement()
      end
    end

    test "posted ids, chains and contracts change nothing", ctx do
      foreign = %{id: "n_" <> String.duplicate("0", 32), chain: "eip155:1"}

      body =
        ctx.owner
        |> endorsement(ctx.draft, ctx.newer, foreign)
        |> Map.merge(%{"id" => foreign.id, "chain" => foreign.chain})

      assert {:error, :bad_signature} == Endorsement.accept(body)
      assert ctx.stored == KeyStore.AdminDb.endorsement()
    end

    test "a gateway URL for another id, beside a good one", ctx do
      urls = [
        "https://node.example/recovery/node",
        "https://gateway.example/recovery/via/n_" <> String.duplicate("0", 32)
      ]

      body = endorsement(ctx.owner, ctx.draft, Map.put(ctx.newer, :urls, urls))

      assert {:error, :foreign_gateway} == Endorsement.accept(body)
      assert ctx.stored == KeyStore.AdminDb.endorsement()
    end

    test "not newer: a replay, the same time, an older one", ctx do
      for changes <- [
            %{},
            %{urls: ["https://other.example/recovery/node"]},
            %{issued_at: 1_791_199_999}
          ] do
        body = endorsement(ctx.owner, ctx.draft, changes)

        assert {:error, :not_newer} == Endorsement.accept(body)
        assert ctx.stored == KeyStore.AdminDb.endorsement()
      end
    end

    test "issued more than a day ahead of this host's clock", ctx do
      body = endorsement(ctx.owner, ctx.draft, %{issued_at: in_a_day() + 10})

      assert {:error, :issued_in_future} == Endorsement.accept(body)
      assert ctx.stored == KeyStore.AdminDb.endorsement()
    end

    test "malformed bodies", ctx do
      body = endorsement(ctx.owner, ctx.draft, ctx.newer)

      for broken <- [
            %{},
            %{"_json" => []},
            Map.delete(body, "operator"),
            %{body | "urls" => []},
            %{body | "urls" => [1]},
            %{body | "issued_at" => "1791200001"}
          ] do
        assert {:error, :malformed} == Endorsement.accept(broken)
      end

      assert {:error, :bad_signature} == Endorsement.accept(%{body | "operator_sig" => nil})
      assert {:error, :bad_signature} == Endorsement.accept(%{body | "operator_sig" => "AA=="})
      assert ctx.stored == KeyStore.AdminDb.endorsement()
    end

    test "everything on a device without an owner", ctx do
      CubDB.delete(Chat.AdminDb.db(), :pq_admin)
      body = endorsement(ctx.owner, ctx.draft, ctx.newer)

      assert {:error, :not_owner} == Endorsement.accept(body)
      assert ctx.stored == KeyStore.AdminDb.endorsement()
    end
  end

  test "accepts one issued a day ahead of this host's clock", %{owner: owner, draft: draft} do
    body = endorsement(owner, draft, %{issued_at: in_a_day()})

    assert :ok == Endorsement.accept(body)
  end

  test "of concurrent endorsements the newest stays", %{owner: owner, draft: draft} do
    results =
      1..30
      |> Enum.map(&endorsement(owner, draft, %{issued_at: 1_791_200_000 + &1}))
      |> Enum.shuffle()
      |> Task.async_stream(&Endorsement.accept/1, max_concurrency: 30)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &(&1 in [:ok, {:error, :not_newer}]))
    assert KeyStore.AdminDb.endorsement().issued_at == 1_791_200_030
  end

  describe "a stored endorsement is not in force" do
    setup %{owner: owner, draft: draft} do
      :ok = owner |> endorsement(draft) |> Endorsement.accept()
    end

    test "for another deployment, or on a host that may not run a node" do
      for changes <- [
            %{chain_id: 1},
            %{chain_id: nil},
            %{secret_recovery_address: "0x" <> String.duplicate("ab", 20)},
            %{node: false}
          ] do
        configure_node(changes)
        refute Endorsement.in_force?(), inspect(changes)
      end

      configure_node()
      assert Endorsement.in_force?()
    end

    test "after the device changed hands, until the new owner endorses", %{draft: draft} do
      new_owner = create_owner()
      refute Endorsement.in_force?()

      assert :ok =
               new_owner
               |> endorsement(draft, %{issued_at: 1_791_200_001})
               |> Endorsement.accept()

      assert Endorsement.in_force?()
    end
  end

  test "answers nothing and makes no key where a node is not allowed" do
    CubDB.delete(Chat.AdminDb.db(), :recovery_node_key)
    configure_node(%{node: false})

    assert {:error, :disabled} == Endorsement.draft()
    assert {:error, :disabled} == Endorsement.descriptor()
    assert {:error, :disabled} == Endorsement.accept(%{})
    assert nil == Chat.AdminDb.get(:recovery_node_key)
  end

  # Helpers

  defp in_a_day, do: TimeKeeper.now_unix() + 24 * 60 * 60
end
