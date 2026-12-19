defmodule Custodian.Release do
  @moduledoc """
  A release and a holding check of node protocol v3 (`pq_recovery_services`
  § Endpoints, messages and gates; the wire forms of v3).

  A release request is the EIP-191 signature of

      Backitup node share request v3
      node: <node id>
      id: <secret id, lowercase>
      recipient: <address, lowercase>
      nonce: <nonce>
      ts: <unix seconds>

  The node recovers the signer's public key, which must be the `recipient`'s,
  spends the nonce, reads `canDecrypt(recipient, id)` from the chain at that
  moment and answers the share as ECIES to the recovered key. Whoever relays a
  signed request gets ciphertext only the recipient opens.

  Refusals, as the TypeScript node: `:malformed` (400); `:stale`, `:future`,
  `:invalid_signature`, `:recipient_mismatch`, `:nonce_used` (401);
  `:not_allowed` while `canDecrypt` is false (403); `:not_held` (404);
  `:chain_bad_answer` (502). An unreachable chain or store is not a refusal:
  the node cannot answer now (503), and the nonce is given back, so the same
  signed request may be sent again. A refusal still spends it.
  """

  use Toolbox.OriginLog

  alias Chat.Recovery.Ecies
  alias Chat.Recovery.Eth.Personal
  alias Custodian.Chain
  alias Custodian.Holdings
  alias Custodian.KeyStore
  alias Custodian.Request

  @type refusal ::
          :malformed
          | :stale
          | :future
          | :invalid_signature
          | :recipient_mismatch
          | :nonce_used
          | :not_allowed
          | :not_held
          | :chain_bad_answer
  @type unavailable :: :chain_unreachable | :store_unavailable
  @type result ::
          {:ok, map()} | {:error, :refused, refusal()} | {:error, :not_running, unavailable()}

  @doc "`{version}` of the share held for `id`; `:not_held` for none or only a staged claim"
  @spec holding(map(), keyword()) :: result()
  def holding(%{"id" => id}, rpc_opts) do
    with {:id, true} <- {:id, Request.secret_id?(id)},
         {:ok, %{version: version}} <- id |> String.downcase() |> held(rpc_opts) do
      {:ok, %{version: version}}
    else
      {:id, false} -> {:error, :refused, :malformed}
      error -> error
    end
  end

  @doc "Releases the share of `params[\"id\"]` to the request's signer, see the moduledoc"
  @spec release(map(), String.t(), keyword()) :: result()
  def release(params, node_id, rpc_opts) do
    with {:ok, request} <- parse(params),
         {:ok, public_key} <- recover(request, node_id),
         :ok <- Request.spend(request.nonce, request.ts),
         {:ok, share} <- held_and_allowed(request, rpc_opts),
         {:ok, plaintext} <- open(share) do
      ["release ", request.id, " to ", request.recipient] |> log(:info)

      {:ok,
       %{
         nodeId: node_id,
         version: share.version,
         share_ecies: Ecies.encrypt(plaintext, public_key)
       }}
    end
  end

  @doc "The text a release request signs"
  @spec message(map(), String.t()) :: String.t()
  def message(request, node_id) do
    [
      "Backitup node share request v3",
      "node: " <> node_id,
      "id: " <> request.id,
      "recipient: " <> request.recipient,
      "nonce: " <> request.nonce,
      "ts: " <> Integer.to_string(request.ts)
    ]
    |> Enum.join("\n")
  end

  defp parse(params) do
    with %{"id" => id, "recipient" => recipient, "nonce" => nonce, "sig" => sig} <- params,
         true <- Request.secret_id?(id),
         true <- Request.address?(recipient),
         true <- Request.nonce_and_sig?(nonce, sig),
         {:ok, ts} <- Request.parse_ts(params["ts"]) do
      {:ok,
       %{
         id: String.downcase(id),
         recipient: String.downcase(recipient),
         nonce: nonce,
         sig: sig,
         ts: ts
       }}
    else
      _ -> {:error, :refused, :malformed}
    end
  end

  defp recover(request, node_id) do
    case request |> message(node_id) |> Personal.recover_public_key(request.sig) do
      {:ok, public_key} ->
        if Personal.address(public_key) == request.recipient,
          do: {:ok, public_key},
          else: {:error, :refused, :recipient_mismatch}

      {:error, :invalid_signature} ->
        {:error, :refused, :invalid_signature}
    end
  end

  # Spent first, so a replay costs no chain call
  defp held_and_allowed(request, rpc_opts) do
    Request.give_back_unless_answered(request.nonce, request.ts, fn ->
      with {:ok, share} <- held(request.id, rpc_opts),
           :ok <- allowed(request, rpc_opts),
           do: {:ok, share}
    end)
  end

  defp held(secret_id, rpc_opts) do
    case Request.with_store(fn -> Holdings.held(secret_id, rpc_opts) end) do
      {:ok, nil} -> {:error, :refused, :not_held}
      {:ok, share} -> {:ok, share}
      error -> Request.chain_error(error)
    end
  end

  defp allowed(request, rpc_opts) do
    case Chain.can_decrypt?(request.recipient, request.id, rpc_opts) do
      {:ok, true} -> :ok
      {:ok, false} -> {:error, :refused, :not_allowed}
      error -> Request.chain_error(error)
    end
  end

  # A share this node key cannot open was deposited under another key: not held
  defp open(share) do
    case KeyStore.AdminDb.decrypt(share.share_ecies) do
      {:ok, plaintext} ->
        {:ok, plaintext}

      {:error, :invalid_ciphertext} ->
        ["held share of ", share.secret_id, " does not open with the node key"] |> log(:error)
        {:error, :refused, :not_held}
    end
  end
end
