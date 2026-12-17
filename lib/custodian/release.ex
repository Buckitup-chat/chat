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
  alias Custodian.Store

  @max_nonce 128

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
    with {:id, true} <- {:id, secret_id?(id)},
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
         :ok <- spend(request),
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
         true <- secret_id?(id),
         true <- address?(recipient),
         true <- is_binary(nonce) and nonce != "" and String.length(nonce) <= @max_nonce,
         true <- is_binary(sig) and sig != "",
         {:ok, ts} <- parse_ts(params["ts"]) do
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

  defp parse_ts(ts) do
    case ts do
      ts when is_integer(ts) and ts >= 0 -> {:ok, ts}
      "" <> digits -> with {ts, ""} when ts >= 0 <- Integer.parse(digits), do: {:ok, ts}
      _ -> :error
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

  defp spend(request) do
    case with_store(fn -> Store.claim_nonce(request.nonce, request.ts) end) do
      :ok -> :ok
      {:error, :used} -> {:error, :refused, :nonce_used}
      {:error, reason} when reason in [:stale, :future] -> {:error, :refused, reason}
      unavailable -> unavailable
    end
  end

  # Spent first, so a replay costs no chain call; given back if the node could
  # not answer
  defp held_and_allowed(request, rpc_opts) do
    result =
      with {:ok, share} <- held(request.id, rpc_opts),
           :ok <- allowed(request, rpc_opts),
           do: {:ok, share}

    with {:error, :not_running, _} <- result do
      with_store(fn -> Store.release_nonce(request.nonce, request.ts) end)
      result
    end
  end

  defp held(secret_id, rpc_opts) do
    case with_store(fn -> Holdings.held(secret_id, rpc_opts) end) do
      {:ok, nil} -> {:error, :refused, :not_held}
      {:ok, share} -> {:ok, share}
      error -> chain_error(error)
    end
  end

  defp allowed(request, rpc_opts) do
    case Chain.can_decrypt?(request.recipient, request.id, rpc_opts) do
      {:ok, true} -> :ok
      {:ok, false} -> {:error, :refused, :not_allowed}
      error -> chain_error(error)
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

  defp chain_error(error) do
    case error do
      {:error, :unreachable} -> {:error, :not_running, :chain_unreachable}
      {:error, :bad_answer} -> {:error, :refused, :chain_bad_answer}
      {:error, :not_running, _} -> error
    end
  end

  # A full disk, a stopped Postgres or a repo not started is not the caller's
  # fault
  defp with_store(fun) do
    fun.()
  rescue
    e ->
      ["store unavailable: ", Exception.format(:error, e, __STACKTRACE__)] |> log(:error)
      {:error, :not_running, :store_unavailable}
  catch
    :exit, reason ->
      ["store unavailable: ", inspect(reason)] |> log(:error)
      {:error, :not_running, :store_unavailable}
  end

  defp secret_id?(id), do: is_binary(id) and id =~ ~r/\A0x[0-9a-fA-F]{64}\z/
  defp address?(address), do: is_binary(address) and address =~ ~r/\A0x[0-9a-fA-F]{40}\z/
end
