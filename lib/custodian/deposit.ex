defmodule Custodian.Deposit do
  @moduledoc """
  A deposit of node protocol v3 (`pq_recovery_services` § Endpoints, messages
  and gates; the wire forms of v3).

  A deposit is `{"id", "version", "share_ecies", "ts", "nonce", "sig"}`:
  `share_ecies` is the share's UTF-8 encrypted to the node key, and `sig` the
  EIP-191 signature of

      Backitup node share deposit v3
      node: <node id>
      id: <secret id, lowercase>
      version: <version>
      share: <sha256 of the plaintext share, hex>
      nonce: <nonce>
      ts: <unix seconds>

  The node opens the share, signs nothing itself and stores `share_ecies` as it
  arrived. The digest binds the signature to this share: the signer the node
  recovers is the depositor only if the share it opened is the one signed.

  The gates, in the TypeScript node's order: the request's form (`400`, `413`
  for a share too large), its time window (`401`), whether the share opens
  (`400`), the signature (`401`), the chain (`503` when it does not answer,
  never "not on chain"). For a secret on chain: the owner signed it (`401`), no
  recovery round is live and the secret is not revoked (`409`), then the
  version (`409` below the one held). A secret not on chain yet is filed under
  its signer, within the caps on staged claims (`429`), and promoted once the
  chain names the owner (`Custodian.Holdings`).

  The nonce is spent with the write, in one transaction: `401` if it was used,
  and a `503` never spends it, so the same signed request may be sent again. A
  refusal (`4xx`) after the chain read spends it, as in the TypeScript node.
  """

  use Toolbox.OriginLog

  alias Chat.Recovery.Eth.Abi
  alias Chat.Recovery.Eth.Personal
  alias Custodian.Chain
  alias Custodian.KeyStore
  alias Custodian.Request
  alias Custodian.Store
  alias Custodian.Store.Share

  # The plaintext share, as the TypeScript node caps it
  @max_share 8192
  # Its ECIES as hex: iv, ephemeral key, mac and the padded ciphertext, and
  # `0x`. Padding lets a little more through; the opened share is checked too.
  @max_share_ecies 2 + 2 * (16 + 33 + 32 + @max_share + 16)
  # The `version` column is a BIGINT
  @max_version 9_223_372_036_854_775_807
  # What the store refuses a write for, besides a used nonce
  @write_refusals [:stale, :future, :stale_version, :too_many_claims]

  @type refusal ::
          :malformed
          | :too_large
          | :undecryptable
          | :stale
          | :future
          | :invalid_signature
          | :nonce_used
          | :owner_mismatch
          | :recovery_in_progress
          | :unknown_round_state
          | :revoked
          | :stale_version
          | :too_many_claims
          | :chain_bad_answer
  @type result ::
          {:ok, map()}
          | {:error, :refused, refusal()}
          | {:error, :not_running, :chain_unreachable | :store_unavailable}

  @doc "Takes the deposit in `params`, see the moduledoc"
  @spec deposit(map(), String.t(), keyword()) :: result()
  def deposit(params, node_id, rpc_opts) do
    with {:ok, request} <- parse(params),
         :ok <- window(request.ts),
         {:ok, share} <- open(request.share_ecies),
         {:ok, signer} <- signer(request, share, node_id),
         {:ok, secret} <- read_secret(request.id, rpc_opts),
         :ok <- file(request, signer, secret) do
      staged? = is_nil(secret)
      ["deposit ", request.id, " v", Integer.to_string(request.version)] |> log(:info)

      {:ok, %{ok: true, nodeId: node_id, staged: staged?}}
    end
  end

  @doc "The text a deposit signs, for the share whose plaintext is `share`"
  @spec message(map(), binary(), String.t()) :: String.t()
  def message(request, share, node_id) do
    [
      "Backitup node share deposit v3",
      "node: " <> node_id,
      "id: " <> request.id,
      "version: " <> Integer.to_string(request.version),
      "share: " <> digest(share),
      "nonce: " <> request.nonce,
      "ts: " <> Integer.to_string(request.ts)
    ]
    |> Enum.join("\n")
  end

  defp digest(share), do: :sha256 |> :crypto.hash(share) |> Base.encode16(case: :lower)

  defp parse(params) do
    with %{"id" => id, "version" => version, "share_ecies" => share_ecies} <- params,
         %{"nonce" => nonce, "sig" => sig} <- params,
         true <- Request.secret_id?(id),
         true <- is_integer(version) and version in 0..@max_version,
         true <- is_binary(share_ecies) and share_ecies != "",
         true <- Request.nonce_and_sig?(nonce, sig),
         {:ok, ts} <- Request.parse_ts(params["ts"]),
         {:size, true} <- {:size, byte_size(share_ecies) <= @max_share_ecies} do
      {:ok,
       %{
         id: String.downcase(id),
         version: version,
         share_ecies: share_ecies,
         nonce: nonce,
         sig: sig,
         ts: ts
       }}
    else
      {:size, false} -> {:error, :refused, :too_large}
      _ -> {:error, :refused, :malformed}
    end
  end

  defp window(ts) do
    case Request.with_store(fn -> Store.check_window(ts) end) do
      :ok -> :ok
      {:error, reason} when reason in [:stale, :future] -> {:error, :refused, reason}
      unavailable -> unavailable
    end
  end

  defp open(share_ecies) do
    case KeyStore.AdminDb.decrypt(share_ecies) do
      {:ok, share} when byte_size(share) > @max_share -> {:error, :refused, :too_large}
      {:ok, share} -> {:ok, share}
      {:error, :invalid_ciphertext} -> {:error, :refused, :undecryptable}
    end
  end

  defp signer(request, share, node_id) do
    case request |> message(share, node_id) |> Personal.recover_address(request.sig) do
      {:ok, signer} -> {:ok, signer}
      {:error, :invalid_signature} -> {:error, :refused, :invalid_signature}
    end
  end

  defp read_secret(secret_id, rpc_opts) do
    case Chain.secret(secret_id, rpc_opts) do
      {:ok, secret} -> {:ok, secret}
      error -> Request.chain_error(error)
    end
  end

  defp file(request, signer, secret) do
    case secret do
      nil ->
        stage_claim(request, signer)

      %{owner: ^signer} = secret ->
        put_owned(request, secret)

      %{owner: owner} ->
        ["deposit ", request.id, " refused: signer ", signer, " is not owner ", owner]
        |> log(:info)

        refuse(request, :owner_mismatch)
    end
  end

  defp stage_claim(request, signer) do
    with :ok <- not_held(request.id) do
      write_share(fn ->
        Store.stage(request.id, request.version, request.share_ecies, signer, nonce(request))
      end)
    end
  end

  # The contract never deletes a secret: a promoted share means it is on chain,
  # and a read that says otherwise is the RPC's failure
  defp not_held(secret_id) do
    case Request.with_store(fn -> Store.holding(secret_id) end) do
      nil ->
        :ok

      %Share{} ->
        ["deposit ", secret_id, ": chain says absent, node holds a promoted share"]
        |> log(:error)

        {:error, :not_running, :chain_unreachable}

      unavailable ->
        unavailable
    end
  end

  defp put_owned(request, secret) do
    case open_for_deposits(request.id, secret) do
      :ok ->
        write_share(fn ->
          Store.put(
            request.id,
            request.version,
            request.share_ecies,
            secret.owner,
            nonce(request)
          )
        end)

      {:refused, reason} ->
        refuse(request, reason)
    end
  end

  # Deposits close while a recovery round is live; a revoked secret is never released
  defp open_for_deposits(secret_id, %{round_state: round_state, revoked: revoked?}) do
    case {Abi.round_state(round_state), revoked?} do
      {{:error, :unknown_round_state}, _} ->
        ["deposit ", secret_id, " refused: round state ", inspect(round_state)] |> log(:error)
        {:refused, :unknown_round_state}

      {{:ok, state}, _} when state not in [:none, :expired] ->
        {:refused, :recovery_in_progress}

      {{:ok, _open}, true} ->
        {:refused, :revoked}

      {{:ok, _open}, false} ->
        :ok
    end
  end

  # A refusal before the write spends the nonce, so a resend is `nonce_used`
  defp refuse(request, reason) do
    with :ok <- Request.spend(request.nonce, request.ts), do: {:error, :refused, reason}
  end

  defp nonce(request), do: {request.nonce, request.ts}

  defp write_share(fun) do
    case Request.with_store(fun) do
      :ok -> :ok
      {:error, :used} -> {:error, :refused, :nonce_used}
      {:error, reason} when reason in @write_refusals -> {:error, :refused, reason}
      unavailable -> unavailable
    end
  end
end
