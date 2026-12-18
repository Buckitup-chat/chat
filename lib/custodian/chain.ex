defmodule Custodian.Chain do
  @moduledoc """
  What the node asks the recovery contract, at the moment it asks
  (`pq_recovery_services` § Endpoints, messages and gates).

  `:unreachable` while the RPC does not answer or none is configured, which
  the node answers `503`: never "the secret does not exist". `:bad_answer` when
  it answers nonsense or a call reverts for another reason, as at an address
  of another contract.

  `rpc_opts` go to `Req` (`plug:` in tests), over those of
  `config :chat, Custodian.Chain, rpc_opts: [...]`.
  """

  alias Chat.Recovery.Config
  alias Chat.Recovery.Eth.Abi
  alias Chat.Recovery.Eth.Revert
  alias Chat.Recovery.Eth.Rpc

  @no_owner "0x0000000000000000000000000000000000000000"

  @type error :: {:error, :unreachable | :bad_answer}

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

  defp read(name, args, rpc_opts) do
    with "" <> url <- Config.rpc_url() || {:error, :unreachable},
         "" <> contract <- Config.secret_recovery_address() || {:error, :unreachable},
         data = Abi.encode_call(:secret_recovery, name, Enum.map(args, &String.downcase/1)),
         {:ok, result} <- Rpc.call(url, contract, data, "latest", configured(rpc_opts)),
         {:ok, value} <- Abi.decode_result(:secret_recovery, name, length(args), result) do
      {:ok, value}
    else
      {:error, {:rpc, code, message, data}} -> {:error, Revert.classify(code, message, data)}
      {:error, :malformed} -> {:error, :bad_answer}
      {:error, _} = error -> error
    end
  end

  defp configured(rpc_opts) do
    :chat
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:rpc_opts, [])
    |> Keyword.merge(rpc_opts)
  end
end
