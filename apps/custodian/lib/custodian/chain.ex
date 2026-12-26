defmodule Custodian.Chain do
  @moduledoc """
  What the node asks the recovery contract, at the moment it asks
  (`pq_recovery_services` § Endpoints, messages and gates).

  `:unreachable` while the RPC does not answer or none is configured, which
  the node answers `503`: never "the secret does not exist". `:bad_answer` when
  it answers nonsense or a call reverts for another reason, as at an address
  of another contract.

  A read takes up to 6 s, 2 to connect and 4 to receive: a deposit makes three,
  and the node is to answer before chat's proxy (30 s) or a gateway (20 s) gives
  up on it. A release then gives its nonce back.

  `rpc_opts` go to `Req` (`plug:` in tests), over those of the deployment
  (`Custodian.Host`).
  """

  alias Custodian.Host
  alias RecoveryCore.Eth.Abi
  alias RecoveryCore.Eth.Revert
  alias RecoveryCore.Eth.Rpc

  @no_owner "0x0000000000000000000000000000000000000000"

  @timeouts [connect_options: [timeout: 2_000], receive_timeout: 4_000]

  @type error :: {:error, :unreachable | :bad_answer}
  @type secret :: %{owner: String.t(), revoked: boolean(), round_state: non_neg_integer()}

  @doc "Whether `account` may decrypt `secret_id` now; `false` for an unknown secret"
  @spec can_decrypt?(String.t(), String.t(), keyword()) :: {:ok, boolean()} | error()
  def can_decrypt?(account, secret_id, rpc_opts \\ []) do
    case read("canDecrypt", [account, secret_id], rpc_opts) do
      {:ok, allowed?} when is_boolean(allowed?) -> {:ok, allowed?}
      {:ok, _} -> {:error, :bad_answer}
      {:error, :not_found} -> {:ok, false}
      {:error, _} = error -> error
    end
  end

  @doc """
  The on-chain owner of `secret_id` (lowercase); `nil` while it is not on chain,
  and for a revoked secret, whose claims are never promoted
  """
  @spec owner(String.t(), keyword()) :: {:ok, String.t() | nil} | error()
  def owner(secret_id, rpc_opts \\ []) do
    case read("getSecret", [secret_id], rpc_opts) do
      {:ok, %{owner: @no_owner}} -> {:ok, nil}
      {:ok, %{revoked: true}} -> {:ok, nil}
      {:ok, %{owner: "0x" <> _ = owner}} -> {:ok, String.downcase(owner)}
      {:ok, _} -> {:error, :bad_answer}
      {:error, :not_found} -> {:ok, nil}
      {:error, _} = error -> error
    end
  end

  @doc """
  What a deposit is gated on: the secret's owner (lowercase), whether it is
  revoked and its raw `roundState`, all read at one block. `nil` while the
  secret is not on chain.

  At one block, so that a load-balanced RPC cannot answer an owner and a round
  state from either side of an `initiateRecovery`.
  """
  @spec secret(String.t(), keyword()) :: {:ok, secret() | nil} | error()
  def secret(secret_id, rpc_opts \\ []) do
    with {:ok, block} <- head(rpc_opts),
         {:ok, %{owner: "0x" <> _ = owner, revoked: revoked}} when is_boolean(revoked) <-
           read("getSecret", [secret_id], rpc_opts, block),
         {:on_chain, true} <- {:on_chain, String.downcase(owner) != @no_owner},
         {:round, {:ok, round_state}} when is_integer(round_state) <-
           {:round, read("roundState", [secret_id], rpc_opts, block)} do
      {:ok, %{owner: String.downcase(owner), revoked: revoked, round_state: round_state}}
    else
      {:on_chain, false} -> {:ok, nil}
      # Once `getSecret` named an owner at that block, an absent secret is a
      # contract this node does not know, as the TypeScript node treats it
      {:round, {:error, :not_found}} -> {:error, :bad_answer}
      {:round, {:error, _} = error} -> error
      {:round, {:ok, _}} -> {:error, :bad_answer}
      {:error, :not_found} -> {:ok, nil}
      {:error, _} = error -> error
      {:ok, _} -> {:error, :bad_answer}
    end
  end

  defp head(rpc_opts) do
    with {:ok, deployment} <- deployment(),
         {:ok, block} <- Rpc.block_number(deployment.rpc_url, merge(deployment, rpc_opts)) do
      {:ok, block}
    else
      {:error, {:rpc, _, _, _}} -> {:error, :unreachable}
      {:error, _} = error -> error
    end
  end

  defp read(name, args, rpc_opts, block \\ "latest") do
    with {:ok, %{rpc_url: url, contract: contract} = deployment} <- deployment(),
         data = Abi.encode_call(:secret_recovery, name, Enum.map(args, &String.downcase/1)),
         {:ok, result} <- Rpc.call(url, contract, data, block, merge(deployment, rpc_opts)),
         {:ok, value} <- Abi.decode_result(:secret_recovery, name, length(args), result) do
      {:ok, value}
    else
      {:error, {:rpc, code, message, data}} -> {:error, Revert.classify(code, message, data)}
      {:error, :malformed} -> {:error, :bad_answer}
      {:error, _} = error -> error
    end
  end

  defp deployment do
    case Host.deployment() do
      nil -> {:error, :unreachable}
      deployment -> {:ok, deployment}
    end
  end

  defp merge(deployment, rpc_opts) do
    @timeouts
    |> Keyword.merge(Map.get(deployment, :rpc_opts, []))
    |> Keyword.merge(rpc_opts)
  end
end
