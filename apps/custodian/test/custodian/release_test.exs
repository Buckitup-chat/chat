defmodule Custodian.ReleaseTest do
  @moduledoc """
  Release and holding check of node protocol v3, as the `backitup-node` tests
  have them. Not async: the host is one per VM.
  """

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.ReleaseFixtures

  alias Custodian.Host
  alias Custodian.KeyStore
  alias Custodian.Release
  alias Custodian.Store
  alias Custodian.Store.Share
  alias Custodian.Test.Chain

  setup do
    KeyStore.load_or_create()
    owner = wallet()
    id = secret_id()
    hold_share(id, owner)

    %{owner: owner, id: id}
  end

  describe "release" do
    test "answers the share encrypted to the key that signed the request", ctx do
      stub_contract(can_decrypt: true)

      assert {:ok, %{nodeId: node_id, version: 1, share_ecies: share_ecies}} =
               release(ctx.owner, ctx.id)

      assert node_id == KeyStore.id()
      assert {:ok, "the-share"} = open_release(share_ecies, ctx.owner)
      assert {:error, :invalid_ciphertext} = open_release(share_ecies, wallet())
    end

    test "a relay of the signed request gets ciphertext only the candidate opens", ctx do
      stub_contract(can_decrypt: true)
      request = release_request(ctx.owner, ctx.id)

      # Whoever posts it, the answer is for the key that signed it
      {:ok, %{share_ecies: share_ecies} = answer} =
        Release.release(request, KeyStore.id(), Chain.rpc_opts())

      refute Map.has_key?(answer, :share)

      refute share_ecies =~ "the-share"
      assert {:ok, "the-share"} = open_release(share_ecies, ctx.owner)
    end

    test "is refused before canDecrypt holds", ctx do
      stub_contract(can_decrypt: false)

      assert {:error, :refused, :not_allowed} = release(ctx.owner, ctx.id)
    end

    test "is refused for a secret the node holds nothing of", ctx do
      stub_contract(can_decrypt: true, owner: nil)

      assert {:error, :refused, :not_held} = release(ctx.owner, secret_id())
    end

    test "serves a claim staged before the secret reached the chain, once it is there" do
      depositor = wallet()
      id = secret_id()
      stage_share(id, depositor, "staged-share")
      stub_contract(can_decrypt: true, owner: depositor)

      assert {:ok, %{share_ecies: share_ecies}} = release(depositor, id)
      assert {:ok, "staged-share"} = open_release(share_ecies, depositor)
    end

    test "an unreachable chain is 503, a revert of another kind 502", ctx do
      stub_contract(can_decrypt: rpc_down())
      assert {:error, :not_running, :chain_unreachable} = release(ctx.owner, ctx.id)

      stub_contract(can_decrypt: reverted())
      assert {:error, :refused, :chain_bad_answer} = release(ctx.owner, ctx.id)
    end

    test "a request signed by another key than the recipient's is refused", ctx do
      request = release_request(wallet(), ctx.id, %{recipient: ctx.owner.address})

      assert {:error, :refused, :recipient_mismatch} = Release.release(request, node_id(), [])
    end

    test "a request for another node is refused", ctx do
      request = release_request(ctx.owner, ctx.id)

      assert {:error, :refused, :recipient_mismatch} = Release.release(request, "n_other", [])
    end

    test "fields the node would sign for are bounded before the signature is checked", ctx do
      request = %{
        release_request(ctx.owner, ctx.id)
        | "sig" => "0x" <> String.duplicate("11", 65)
      }

      # A signature checked first would be the reason
      assert {:error, :refused, :invalid_signature} = Release.release(request, node_id(), [])

      for broken <- [
            %{request | "nonce" => "n" <> String.duplicate("\u0301", 64)},
            %{request | "nonce" => "n" <> <<0>>},
            %{request | "ts" => String.duplicate("1", 20)}
          ] do
        assert {:error, :refused, :malformed} = Release.release(broken, node_id(), [])
      end
    end

    test "a nonce is used once, also by a refused release", ctx do
      stub_contract(can_decrypt: false)
      request = release_request(ctx.owner, ctx.id)

      assert {:error, :refused, :not_allowed} =
               Release.release(request, node_id(), Chain.rpc_opts())

      assert {:error, :refused, :nonce_used} =
               Release.release(request, node_id(), Chain.rpc_opts())
    end

    test "the same request sent again after a 503 from canDecrypt is served", ctx do
      request = release_request(ctx.owner, ctx.id)

      stub_contract(can_decrypt: rpc_down())

      assert {:error, :not_running, :chain_unreachable} =
               Release.release(request, node_id(), Chain.rpc_opts())

      stub_contract(can_decrypt: true)
      assert {:ok, %{version: 1}} = Release.release(request, node_id(), Chain.rpc_opts())
    end

    test "the same request sent again after a 503 while settling a claim is served" do
      depositor = wallet()
      id = secret_id()
      stage_share(id, depositor)
      request = release_request(depositor, id)

      Chain.stub_answers(fn _ -> rpc_down() end)

      assert {:error, :not_running, :chain_unreachable} =
               Release.release(request, node_id(), Chain.rpc_opts())

      stub_contract(can_decrypt: true, owner: depositor)
      assert {:ok, %{version: 1}} = Release.release(request, node_id(), Chain.rpc_opts())
    end

    test "a claim staged for a revoked secret is not released" do
      depositor = wallet()
      id = secret_id()
      stage_share(id, depositor)
      stub_contract(can_decrypt: true, owner: depositor, revoked: true)

      assert {:error, :refused, :not_held} = release(depositor, id)
    end

    test "a request out of its time window is refused", ctx do
      old = release_request(ctx.owner, ctx.id, %{ts: Host.now_unix() - 400})
      ahead = release_request(ctx.owner, ctx.id, %{ts: Host.now_unix() + 60})

      assert {:error, :refused, :stale} = Release.release(old, node_id(), [])
      assert {:error, :refused, :future} = Release.release(ahead, node_id(), [])
    end

    test "a malformed request is refused before anything is spent on it", ctx do
      request = release_request(ctx.owner, ctx.id)

      for broken <- [
            %{request | "id" => "0x1234"},
            %{request | "recipient" => "owner"},
            %{request | "nonce" => String.duplicate("n", 129)},
            %{request | "ts" => "soon"},
            Map.delete(request, "sig")
          ] do
        assert {:error, :refused, :malformed} = Release.release(broken, node_id(), [])
      end

      assert {:error, :refused, :invalid_signature} =
               Release.release(%{request | "sig" => "0xdead"}, node_id(), [])
    end

    test "signs the text of the TypeScript node, byte for byte" do
      request = %{id: "0xabc", recipient: "0xdef", nonce: "n-2", ts: 1_700_000_000}

      assert Release.message(request, "node-b") ==
               "Backitup node share request v3\nnode: node-b\nid: 0xabc\nrecipient: 0xdef\nnonce: n-2\nts: 1700000000"
    end
  end

  describe "holding" do
    test "answers the version of a held share, and not_held otherwise", ctx do
      assert {:ok, %{version: 1}} = Release.holding(%{"id" => ctx.id}, [])
      assert {:error, :refused, :not_held} = Release.holding(%{"id" => secret_id()}, [])
    end

    test "a staged claim is not a holding until the chain names its owner" do
      depositor = wallet()
      id = secret_id()
      stage_share(id, depositor)

      stub_contract(owner: nil)
      assert {:error, :refused, :not_held} = holding(id)

      stub_contract(owner: depositor)
      assert {:ok, %{version: 1}} = holding(id)
    end

    test "a claim staged for a revoked secret is not promoted" do
      depositor = wallet()
      id = secret_id()
      stage_share(id, depositor)
      stub_contract(owner: depositor, revoked: true)

      assert {:error, :refused, :not_held} = holding(id)
      assert Store.claims?(id)
    end

    test "a wiped node reports not holding", ctx do
      Repo.delete_all(Share)

      assert {:error, :refused, :not_held} = Release.holding(%{"id" => ctx.id}, [])
    end

    test "an unreachable chain while a claim waits is 503" do
      id = secret_id()
      stage_share(id, wallet())
      Chain.stub_answers(fn _ -> rpc_down() end)

      assert {:error, :not_running, :chain_unreachable} = holding(id)
    end

    test "a malformed id is refused" do
      assert {:error, :refused, :malformed} = Release.holding(%{"id" => "0x01"}, [])
    end
  end

  # Helpers

  defp release(signer, id),
    do: signer |> release_request(id) |> Release.release(node_id(), Chain.rpc_opts())

  defp holding(id), do: Release.holding(%{"id" => id}, Chain.rpc_opts())

  defp node_id, do: KeyStore.id()
end
