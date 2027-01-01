defmodule RecoveryCore.Eth.Rpc do
  @moduledoc """
  The Ethereum JSON-RPC reads the recovery services make: `eth_blockNumber`,
  `eth_chainId`, `eth_getBlockByNumber`, `eth_getLogs`, `eth_call`.

  Two failures, kept apart so a caller can tell the chain's answer from its
  absence (and answer `503` on the latter):

    * `{:error, :unreachable}` — no usable JSON-RPC answer: transport error,
      timeout, a body that is not a JSON-RPC response, a result that is not
      what the method returns;
    * `{:error, {:rpc, code, message, data}}` — the node answered with an
      error object (a revert included), whatever the HTTP status. `data` is as
      the node sent it, `nil` when it sent none: nodes disagree on its form.

  `opts` go to `Req` (e.g. `receive_timeout:`, `plug:` in tests).
  """

  @defaults [receive_timeout: 10_000, retry: false]

  @type error :: {:error, :unreachable | {:rpc, integer(), String.t(), term()}}

  @doc "The latest block number."
  @spec block_number(String.t(), keyword()) :: {:ok, non_neg_integer()} | error()
  def block_number(url, opts \\ []) do
    with {:ok, quantity} <- request(url, "eth_blockNumber", [], opts) do
      from_quantity(quantity)
    end
  end

  @doc "The chain the node is on."
  @spec chain_id(String.t(), keyword()) :: {:ok, non_neg_integer()} | error()
  def chain_id(url, opts \\ []) do
    with {:ok, quantity} <- request(url, "eth_chainId", [], opts) do
      from_quantity(quantity)
    end
  end

  @doc "When `block` (number or tag) was produced, in unix seconds."
  @spec block_timestamp(String.t(), non_neg_integer() | String.t(), keyword()) ::
          {:ok, non_neg_integer()} | error()
  def block_timestamp(url, block, opts \\ []) do
    case request(url, "eth_getBlockByNumber", [to_block(block), false], opts) do
      {:ok, %{"timestamp" => timestamp}} -> from_quantity(timestamp)
      {:ok, _} -> {:error, :unreachable}
      error -> error
    end
  end

  @doc """
  Raw logs in the block range `from..to` (inclusive) of `addresses`,
  optionally filtered by `topics` (JSON-RPC topic filter, `0x` hex).
  """
  @spec get_logs(String.t(), Range.t(), [String.t()], list(), keyword()) ::
          {:ok, [map()]} | error()
  def get_logs(url, from..to//_, addresses, topics \\ [], opts \\ []) do
    filter = %{
      "fromBlock" => to_quantity(from),
      "toBlock" => to_quantity(to),
      "address" => addresses,
      "topics" => topics
    }

    case request(url, "eth_getLogs", [filter], opts) do
      {:ok, logs} when is_list(logs) -> {:ok, logs}
      {:ok, _} -> {:error, :unreachable}
      error -> error
    end
  end

  @doc "`eth_call` of `data` (`0x` hex calldata) on `to`, at `block` (number or tag)."
  @spec call(String.t(), String.t(), String.t(), non_neg_integer() | String.t(), keyword()) ::
          {:ok, String.t()} | error()
  def call(url, to, data, block \\ "latest", opts \\ []) do
    case request(url, "eth_call", [%{"to" => to, "data" => data}, to_block(block)], opts) do
      {:ok, "0x" <> _ = result} -> {:ok, result}
      {:ok, _} -> {:error, :unreachable}
      error -> error
    end
  end

  defp request(url, method, params, opts) do
    body = %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params}

    @defaults
    |> Keyword.merge(opts)
    |> Keyword.merge(url: url, json: body)
    |> Req.post()
    |> case do
      {:ok, %Req.Response{status: 200, body: %{"result" => result}}} -> {:ok, result}
      {:ok, %Req.Response{body: %{"error" => error}}} -> rpc_error(error)
      _ -> {:error, :unreachable}
    end
  end

  defp rpc_error(%{"code" => code, "message" => message} = error)
       when is_integer(code) and is_binary(message),
       do: {:error, {:rpc, code, message, error["data"]}}

  defp rpc_error(_), do: {:error, :unreachable}

  defp from_quantity(quantity) do
    with "0x" <> hex <- quantity,
         {number, ""} when number >= 0 <- Integer.parse(hex, 16) do
      {:ok, number}
    else
      _ -> {:error, :unreachable}
    end
  end

  defp to_block(tag) when is_binary(tag), do: tag
  defp to_block(number), do: to_quantity(number)

  defp to_quantity(n), do: "0x" <> Integer.to_string(n, 16)
end
