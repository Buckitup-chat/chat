defmodule Custodian.DepositTest do
  @moduledoc """
  Deposits of node protocol v3, as the `backitup-node` tests have them. Not
  async: the host is one per VM.
  """

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.DepositFixtures

  import Custodian.Test.ReleaseFixtures,
    only: [hold_share: 3, rpc_down: 0, secret_id: 0, wallet: 0]

  alias Custodian.Deposit
  alias Custodian.Host
  alias Custodian.KeyStore
  alias Custodian.Release
  alias Custodian.Store
  alias Custodian.Test.Chain
  alias RecoveryCore.Ecies

  setup do
    KeyStore.load_or_create()
    %{owner: wallet(), id: secret_id()}
  end

  test "signs this exact text" do
    request = %{id: "0xab", version: 3, nonce: "n1", ts: 1_700_000_000}

    assert Deposit.message(request, "the-share", "n_node") ==
             """
             Backitup node share deposit v3
             node: n_node
             id: 0xab
             version: 3
             share: #{:sha256 |> :crypto.hash("the-share") |> Base.encode16(case: :lower)}
             nonce: n1
             ts: 1700000000\
             """
  end

  describe "for a secret on chain" do
    test "stores the owner's share as it arrived, opening only under the node key", ctx do
      stub_secret(owner: ctx.owner)
      request = deposit_request(ctx.owner, ctx.id)

      assert {:ok, %{ok: true, staged: false, nodeId: "n_" <> _}} = deposit(request)

      share = Store.holding(ctx.id)
      assert share.share_ecies == request["share_ecies"]
      assert {:ok, "the-share"} = KeyStore.decrypt(share.share_ecies)
      assert {:error, :invalid_ciphertext} = Ecies.decrypt(share.share_ecies, other_key())
    end

    defp other_key, do: Curvy.generate_key() |> Curvy.Key.to_privkey()

    test "reads the owner and the round state at one block", ctx do
      stub_secret(owner: ctx.owner)
      {:ok, _} = ctx.owner |> deposit_request(ctx.id) |> deposit()

      block = "0x" <> Integer.to_string(head(), 16)
      assert_received {:eth_call, "getSecret", ^block}
      assert_received {:eth_call, "roundState", ^block}
    end

    test "refuses a share signed by anyone but the owner", ctx do
      stub_secret(owner: ctx.owner)

      assert {:error, :refused, :owner_mismatch} =
               wallet() |> deposit_request(ctx.id) |> deposit()

      assert nil == Store.holding(ctx.id)
    end

    test "refuses a share other than the one signed as not the owner's", ctx do
      stub_secret(owner: ctx.owner)
      request = deposit_request(ctx.owner, ctx.id, "sent", %{signed_share: "signed"})

      assert {:error, :refused, :owner_mismatch} = deposit(request)
      assert nil == Store.holding(ctx.id)
    end

    test "a round state that says the secret is absent is a bad answer", ctx do
      stub_secret(owner: ctx.owner, round_state: secret_does_not_exist())
      request = deposit_request(ctx.owner, ctx.id)

      assert {:error, :refused, :chain_bad_answer} = deposit(request)
      assert nil == Store.holding(ctx.id)

      stub_secret(owner: ctx.owner)
      assert {:ok, %{staged: false}} = deposit(request)
    end

    test "keeps the share a live round started with", ctx do
      stub_secret(owner: ctx.owner, round_state: 0)
      {:ok, _} = ctx.owner |> deposit_request(ctx.id, "before-the-round") |> deposit()

      for live <- [1, 2, 3] do
        stub_secret(owner: ctx.owner, round_state: live)

        assert {:error, :refused, :recovery_in_progress} =
                 ctx.owner |> deposit_request(ctx.id, "mangled-in-#{live}") |> deposit()

        assert held(ctx.id) == "before-the-round"
      end

      stub_secret(owner: ctx.owner, round_state: 7)

      assert {:error, :refused, :unknown_round_state} =
               ctx.owner |> deposit_request(ctx.id, "mangled-in-7") |> deposit()

      stub_secret(owner: ctx.owner, round_state: 4)
      assert {:ok, _} = ctx.owner |> deposit_request(ctx.id, "after-expiry") |> deposit()
      assert held(ctx.id) == "after-expiry"
    end

    test "refuses a revoked secret", ctx do
      stub_secret(owner: ctx.owner, revoked: true)

      assert {:error, :refused, :revoked} = ctx.owner |> deposit_request(ctx.id) |> deposit()
    end

    test "refuses a version below the one held, takes the same one again", ctx do
      stub_secret(owner: ctx.owner)
      {:ok, _} = ctx.owner |> deposit_request(ctx.id, "v2", %{version: 2}) |> deposit()

      assert {:error, :refused, :stale_version} =
               ctx.owner |> deposit_request(ctx.id, "v1", %{version: 1}) |> deposit()

      assert {:ok, _} =
               ctx.owner |> deposit_request(ctx.id, "v2-again", %{version: 2}) |> deposit()

      assert held(ctx.id) == "v2-again"
    end
  end

  describe "for a secret not on chain yet" do
    test "files it under its signer, promoted once the chain names that owner", ctx do
      stub_secret(owner: nil)

      assert {:ok, %{staged: true}} = ctx.owner |> deposit_request(ctx.id) |> deposit()
      assert {:error, :refused, :not_held} = Release.holding(%{"id" => ctx.id}, rpc_opts())

      stub_secret(owner: ctx.owner)
      assert {:ok, %{version: 1}} = Release.holding(%{"id" => ctx.id}, rpc_opts())
    end

    test "a share signed over another share is filed under nobody's address", ctx do
      stub_secret(owner: nil)
      request = deposit_request(ctx.owner, ctx.id, "sent", %{signed_share: "signed"})

      assert {:ok, %{staged: true}} = deposit(request)

      stub_secret(owner: ctx.owner)
      assert {:error, :refused, :not_held} = Release.holding(%{"id" => ctx.id}, rpc_opts())
    end

    test "a chain that says absent while a promoted share is held is a chain failure", ctx do
      hold_share(ctx.id, ctx.owner, "v1")
      stub_secret(owner: nil)
      request = deposit_request(ctx.owner, ctx.id, "v2", %{version: 2})

      assert {:error, :not_running, :chain_unreachable} = deposit(request)
      refute Store.claims?(ctx.id)
      assert held(ctx.id) == "v1"

      stub_secret(owner: ctx.owner)
      assert {:ok, %{staged: false}} = deposit(request)
    end
  end

  describe "refuses before it asks the chain" do
    test "a request of the wrong form", ctx do
      stub_secret(owner: ctx.owner)
      good = deposit_request(ctx.owner, ctx.id)

      for broken <- [
            %{good | "id" => "0x1234"},
            %{good | "version" => 1.5},
            %{good | "version" => -1},
            %{good | "version" => 9_223_372_036_854_775_808},
            %{good | "share_ecies" => ""},
            %{good | "nonce" => String.duplicate("n", 129)},
            %{good | "nonce" => "n" <> String.duplicate("\u0301", 64)},
            %{good | "nonce" => "n" <> <<0>>},
            %{good | "sig" => good["sig"] <> "00"},
            Map.delete(good, "sig")
          ] do
        assert {:error, :refused, :malformed} = deposit(broken)
      end

      refute_received {:eth_call, _, _}
    end

    test "a share too large", ctx do
      big = deposit_request(ctx.owner, ctx.id, String.duplicate("s", 8193))

      assert {:error, :refused, :too_large} = deposit(big)
    end

    test "a request out of its time window", ctx do
      stub_secret(owner: ctx.owner)
      now = Host.now_unix()

      assert {:error, :refused, :stale} =
               ctx.owner |> deposit_request(ctx.id, "s", %{ts: now - 400}) |> deposit()

      assert {:error, :refused, :future} =
               ctx.owner |> deposit_request(ctx.id, "s", %{ts: now + 60}) |> deposit()

      refute_received {:eth_call, _, _}
    end

    test "a share the node key does not open", ctx do
      foreign = Ecies.encrypt("the-share", other_public_key())
      request = deposit_request(ctx.owner, ctx.id, "the-share", %{share_ecies: foreign})

      assert {:error, :refused, :undecryptable} = deposit(request)
    end

    defp other_public_key, do: Curvy.generate_key() |> Curvy.Key.to_pubkey()

    test "a signature that does not recover", ctx do
      request = %{deposit_request(ctx.owner, ctx.id) | "sig" => "0xdead"}

      assert {:error, :refused, :invalid_signature} = deposit(request)
    end
  end

  describe "the nonce" do
    test "is used once", ctx do
      stub_secret(owner: ctx.owner)
      request = deposit_request(ctx.owner, ctx.id)

      assert {:ok, _} = deposit(request)
      assert {:error, :refused, :nonce_used} = deposit(request)
    end

    test "is spent by a refusal", ctx do
      stub_secret(owner: ctx.owner)
      request = deposit_request(wallet(), ctx.id)

      assert {:error, :refused, :owner_mismatch} = deposit(request)
      assert {:error, :refused, :nonce_used} = deposit(request)
    end

    test "is not spent when the chain does not answer, nor is anything stored", ctx do
      request = deposit_request(ctx.owner, ctx.id)
      stub_secret(head: rpc_down())

      assert {:error, :not_running, :chain_unreachable} = deposit(request)

      stub_secret(owner: ctx.owner, round_state: rpc_down())
      assert {:error, :not_running, :chain_unreachable} = deposit(request)
      assert nil == Store.holding(ctx.id)

      stub_secret(owner: ctx.owner)
      assert {:ok, _} = deposit(request)
    end
  end

  test "a revert that is not SecretDoesNotExist() is a bad answer, not an absent secret", ctx do
    stub_secret(get_secret: %{"error" => %{"code" => 3, "message" => "execution reverted"}})

    assert {:error, :refused, :chain_bad_answer} =
             ctx.owner |> deposit_request(ctx.id) |> deposit()

    assert {:error, :refused, :not_held} = Release.holding(%{"id" => ctx.id}, rpc_opts())
  end

  # Helpers

  defp deposit(request), do: Deposit.deposit(request, KeyStore.id(), rpc_opts())
  defp rpc_opts, do: Chain.rpc_opts()

  defp held(secret_id) do
    {:ok, share} =
      secret_id |> Store.holding() |> Map.fetch!(:share_ecies) |> KeyStore.decrypt()

    share
  end
end
