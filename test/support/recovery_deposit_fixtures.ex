defmodule Chat.Test.RecoveryDepositFixtures do
  @moduledoc """
  Deposits of node protocol v3 in tests: a depositor's signed request and the
  contract's answers to what a deposit reads.

  The chain answers through `Chat.Test.RecoveryChain`'s `Req.Test` stub; pass
  `Chat.Test.RecoveryChain.rpc_opts/0` to what reads it. Every `eth_call` is
  reported to the test process as `{:eth_call, name, block_tag}`.
  """

  import Chat.Test.RecoveryReleaseFixtures, only: [personal_sign: 2]

  alias Chat.Recovery.Ecies
  alias Chat.Recovery.Eth.Abi.Codec
  alias Chat.Recovery.Eth.Abi.Definitions
  alias Chat.Test.RecoveryChain
  alias Chat.TimeKeeper
  alias Custodian.Deposit
  alias Custodian.KeyStore

  @head 1_000

  @doc "The block the stubbed chain is at"
  def head, do: @head

  @doc """
  The body of a deposit of `share` that `signer` signed. `attrs` override the
  fields; `signed_share:` signs the digest of another share than the one sent.
  """
  def deposit_request(signer, secret_id, share \\ "the-share", attrs \\ %{}) do
    {signed_share, attrs} = Map.pop(attrs, :signed_share, share)

    request =
      Map.merge(
        %{
          id: secret_id,
          version: 1,
          share_ecies: Ecies.encrypt(share, KeyStore.AdminDb.public_key()),
          nonce: "d" <> Integer.to_string(System.unique_integer([:positive])),
          ts: TimeKeeper.now_unix()
        },
        attrs
      )

    request
    |> Map.update!(:id, &String.downcase/1)
    |> Deposit.message(signed_share, KeyStore.AdminDb.id())
    |> personal_sign(signer.key)
    |> then(
      &%{
        "id" => request.id,
        "version" => request.version,
        "share_ecies" => request.share_ecies,
        "nonce" => request.nonce,
        "ts" => request.ts,
        "sig" => &1
      }
    )
  end

  @doc """
  The contract as `answers` say: `owner:` a wallet, or `nil` for a secret not
  on chain; `revoked:` (false); `round_state:` the raw `uint8` (0, `None`);
  `can_decrypt:` (true). `get_secret:`, `round_state:` or `head:` may be an RPC
  error map instead.
  """
  def stub_secret(answers) do
    test = self()

    fn
      %{"method" => "eth_blockNumber"} ->
        answers |> Keyword.get(:head, @head) |> head_answer()

      %{"method" => "eth_call", "params" => [%{"data" => data}, block_tag]} ->
        name = function_name(data)
        send(test, {:eth_call, name, block_tag})
        answer(name, answers)
    end
    |> RecoveryChain.stub_answers()
  end

  defp head_answer(head) do
    case head do
      %{"error" => _} -> head
      number -> %{"result" => "0x" <> Integer.to_string(number, 16)}
    end
  end

  defp answer(name, answers) do
    case name do
      "getSecret" -> get_secret(Keyword.get(answers, :get_secret), answers)
      "roundState" -> answers |> Keyword.get(:round_state, 0) |> encoded({:uint, 8})
      "canDecrypt" -> answers |> Keyword.get(:can_decrypt, true) |> encoded(:bool)
    end
  end

  defp get_secret(%{"error" => _} = error, _answers), do: error

  defp get_secret(nil, answers) do
    case Keyword.get(answers, :owner) do
      nil ->
        secret_does_not_exist()

      %{address: owner} ->
        %{"result" => secret_result(owner, Keyword.get(answers, :revoked, false))}
    end
  end

  defp encoded(%{"error" => _} = error, _type), do: error
  defp encoded(value, type), do: %{"result" => Codec.encode([type], [value]) |> Codec.hex()}

  @doc "What the contract reverts with for an id it does not have: `SecretDoesNotExist()`"
  def secret_does_not_exist,
    do: %{"error" => %{"code" => 3, "message" => "execution reverted", "data" => "0x9a117e98"}}

  defp secret_result(owner, revoked) do
    %{outputs: outputs} = Definitions.function(:secret_recovery, "getSecret", 1)
    {_names, types} = Enum.unzip(outputs)
    values = [owner, revoked, "", 2, 0, 0, 0, false, owner, 0, 1]

    types |> Codec.encode(values) |> Codec.hex()
  end

  defp function_name(data) do
    Enum.find(["getSecret", "roundState", "canDecrypt"], fn name ->
      arity = if name == "canDecrypt", do: 2, else: 1
      selector = Definitions.function(:secret_recovery, name, arity).selector |> Codec.hex()
      String.starts_with?(data, selector)
    end)
  end
end
