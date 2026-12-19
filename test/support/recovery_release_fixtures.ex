defmodule Chat.Test.RecoveryReleaseFixtures do
  @moduledoc """
  Release requests of node protocol v3 in tests: a candidate's wallet, its
  signed request, a share held by the node and the contract's answers.

  The chain answers through `Chat.Test.RecoveryChain`'s `Req.Test` stub; pass
  `Chat.Test.RecoveryChain.rpc_opts/0` to what reads it.
  """

  alias Chat.Recovery.Ecies
  alias Chat.Recovery.Eth.Abi.Codec
  alias Chat.Recovery.Eth.Abi.Definitions
  alias Chat.Recovery.Eth.Personal
  alias Chat.Test.RecoveryChain
  alias Chat.Test.RecoveryNodeFixtures
  alias Chat.TimeKeeper
  alias Custodian.KeyStore
  alias Custodian.Release
  alias Custodian.Store

  @doc "A wallet: its Curvy key and lowercase address"
  def wallet do
    key = Curvy.generate_key()
    %{key: key, address: key |> Curvy.Key.to_pubkey(compressed: false) |> Personal.address()}
  end

  def secret_id, do: "0x" <> Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)

  @doc "The body of a release request `signer` signed for `recipient` (the signer by default)"
  def release_request(signer, secret_id, attrs \\ %{}) do
    request =
      Map.merge(
        %{
          id: secret_id,
          recipient: signer.address,
          nonce: "n" <> Integer.to_string(System.unique_integer([:positive])),
          ts: TimeKeeper.now_unix()
        },
        attrs
      )

    request
    |> Release.message(KeyStore.AdminDb.id())
    |> personal_sign(signer.key)
    |> then(
      &%{
        "id" => request.id,
        "recipient" => request.recipient,
        "nonce" => request.nonce,
        "ts" => request.ts,
        "sig" => &1
      }
    )
  end

  @doc "EIP-191 signature, `0x` hex of `r‖s‖v`, as ethers' `signMessage` makes it"
  def personal_sign(message, key) do
    <<prefix, rs::binary-64>> =
      message |> Personal.hash() |> Curvy.sign(key, hash: :none, compact: true, normalize: true)

    "0x" <> Base.encode16(rs <> <<27 + rem(prefix - 27, 4)>>, case: :lower)
  end

  @doc "Opens a release's `share_ecies` with `wallet`'s key"
  def open_release(share_ecies, wallet),
    do: Ecies.decrypt(share_ecies, Curvy.Key.to_privkey(wallet.key))

  @doc "Stores `share` as deposited by `owner`: ECIES to the node key"
  def hold_share(secret_id, owner, share \\ "the-share", version \\ 1) do
    :ok =
      Store.put(
        secret_id,
        version,
        Ecies.encrypt(share, KeyStore.AdminDb.public_key()),
        owner.address,
        RecoveryNodeFixtures.fresh_nonce()
      )
  end

  @doc "Stages `share` under `depositor`, as a deposit made before the secret reached the chain"
  def stage_share(secret_id, depositor, share \\ "the-share", version \\ 1) do
    :ok =
      Store.stage(
        secret_id,
        version,
        Ecies.encrypt(share, KeyStore.AdminDb.public_key()),
        depositor.address,
        RecoveryNodeFixtures.fresh_nonce()
      )
  end

  @doc """
  The contract as `answers` say: `can_decrypt:` a boolean or an RPC error map,
  `owner:` the secret's owner address or `nil` for a secret not on chain,
  `revoked: true` for a revoked one.
  """
  def stub_contract(answers) do
    can_decrypt = selector("canDecrypt", 2)
    get_secret = selector("getSecret", 1)

    RecoveryChain.stub_answers(fn %{"method" => "eth_call", "params" => [%{"data" => data}, _]} ->
      cond do
        String.starts_with?(data, can_decrypt) ->
          answer_can_decrypt(Keyword.get(answers, :can_decrypt))

        String.starts_with?(data, get_secret) ->
          answer_get_secret(Keyword.get(answers, :owner), Keyword.get(answers, :revoked, false))
      end
    end)
  end

  @doc "An RPC error that is the node's own, not the contract's"
  def rpc_down, do: %{"error" => %{"code" => -32_005, "message" => "rate limited"}}

  @doc "A revert that is not the contract's `SecretDoesNotExist()`"
  def reverted,
    do: %{"error" => %{"code" => 3, "message" => "execution reverted", "data" => "0x"}}

  defp answer_can_decrypt(answer) do
    case answer do
      allowed? when is_boolean(allowed?) ->
        %{"result" => Codec.encode([:bool], [allowed?]) |> Codec.hex()}

      %{"error" => _} ->
        answer
    end
  end

  defp answer_get_secret(owner, revoked?) do
    case owner do
      nil ->
        %{"error" => %{"code" => 3, "message" => "execution reverted", "data" => "0x9a117e98"}}

      %{address: address} ->
        %{"result" => secret_result(address, revoked?)}
    end
  end

  defp secret_result(owner, revoked?) do
    %{outputs: outputs} = Definitions.function(:secret_recovery, "getSecret", 1)
    {_names, types} = Enum.unzip(outputs)
    values = [owner, revoked?, "", 2, 0, 0, 0, false, owner, 0, 1]

    types |> Codec.encode(values) |> Codec.hex()
  end

  defp selector(name, arity),
    do: Definitions.function(:secret_recovery, name, arity).selector |> Codec.hex()
end
