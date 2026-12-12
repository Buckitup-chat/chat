defmodule Chat.Recovery.Indexer.Reader do
  @moduledoc """
  One pass of the indexer: the next range of blocks from the chain into the
  store. Keeps no state of its own; the cursor says where to go on.
  """

  use Toolbox.OriginLog

  alias Chat.Recovery.Eth.Abi
  alias Chat.Recovery.Eth.Rpc
  alias Chat.Recovery.Indexer.Store

  # Both as in the TypeScript indexer. The newest blocks may still be replaced,
  # and an RPC node may know the head before it has the logs up to it.
  @blocks_behind 5
  @max_range 2_000

  @doc "The most blocks one pass reads; a provider may refuse fewer"
  def max_range, do: @max_range

  @type source :: %{
          deployment: Store.deployment(),
          rpc_url: String.t(),
          rpc_opts: keyword(),
          reorg_depth: non_neg_integer()
        }

  @doc """
  Whether the RPC node is on the deployment's chain. A wrong `RPC_URL` would
  otherwise idle below the start block or move the cursor past the events.
  """
  @spec check_chain(source()) :: :ok | {:error, String.t()} | Rpc.error()
  def check_chain(%{deployment: %{chain_id: chain_id}} = source) do
    case Rpc.chain_id(source.rpc_url, source.rpc_opts) do
      {:ok, ^chain_id} -> :ok
      {:ok, other} -> {:error, "RPC_URL is on chain #{other}, CHAIN_ID is #{chain_id}"}
      error -> error
    end
  end

  @doc """
  Reads the next range of at most `range` blocks into `repo`. With `rewind?`
  it starts `reorg_depth` blocks before the cursor, though never before the
  start block.

  `:idle` when there is no block to read yet, `:behind` when more are left
  after this range, `:caught_up` when none are.
  """
  @spec pass(module(), source(), boolean(), pos_integer()) ::
          {:ok, :idle | :behind | :caught_up} | Rpc.error()
  def pass(repo, source, rewind?, range \\ @max_range) do
    with {:ok, head} <- Rpc.block_number(source.rpc_url, source.rpc_opts) do
      from = repo |> Store.cursor(source.deployment) |> next_block(source, rewind?)
      last = head - @blocks_behind

      if from > last do
        Store.saw_head(repo, source.deployment, head)
        {:ok, :idle}
      else
        index(repo, source, from..min(from + range - 1, last), {last, head})
      end
    end
  end

  defp index(repo, source, _from..to//_ = range, {last, head}) do
    with {:ok, events} <- read(source, range) do
      Store.save(repo, source.deployment, events, range, head)
      {:ok, if(to < last, do: :behind, else: :caught_up)}
    end
  end

  defp next_block(cursor, %{deployment: %{start_block: start_block}} = source, rewind?) do
    case cursor do
      %{indexed_block: indexed} when is_integer(indexed) and rewind? ->
        max(indexed + 1 - source.reorg_depth, start_block)

      %{indexed_block: indexed} when is_integer(indexed) ->
        indexed + 1

      _ ->
        start_block
    end
  end

  defp read(source, range) do
    with {:ok, logs} <- get_logs(source, range),
         events = Enum.flat_map(logs, &decode/1),
         {:ok, timestamps} <- timestamps(source, events, logs) do
      {:ok, Enum.map(events, &row(&1, source.deployment.chain_id, timestamps))}
    end
  end

  # A log without its place on the chain is an RPC fault, not an empty range
  defp get_logs(%{deployment: deployment} = source, range) do
    addresses = [deployment.secret_recovery_address, deployment.key_registry_address]

    with {:ok, logs} <- Rpc.get_logs(source.rpc_url, range, addresses, [], source.rpc_opts) do
      if Enum.all?(logs, &log?/1),
        do: {:ok, logs},
        else: {:error, :unreachable}
    end
  end

  # Without its place on the chain a log would be skipped as undecodable and lost
  defp log?(log) do
    match?(
      %{
        "topics" => [_ | _],
        "data" => "0x" <> _,
        "blockNumber" => "0x" <> _,
        "logIndex" => "0x" <> _,
        "transactionHash" => "0x" <> _,
        "address" => "0x" <> _
      },
      log
    )
  end

  # A log that does not decode now never will: skipping it keeps the rest coming
  defp decode(log) do
    case Abi.decode_log(log) do
      {:ok, event} ->
        [event]

      {:error, reason} ->
        ["skipped log ", inspect(log["transactionHash"]), " #", inspect(log["logIndex"])]
        |> Enum.concat([": ", inspect(reason)])
        |> log(:warning)

        []
    end
  end

  # Many nodes put the block's time in the log: one request less per block
  defp timestamps(source, events, logs) do
    in_logs =
      logs
      |> Enum.map(&{quantity(&1["blockNumber"]), quantity(&1["blockTimestamp"])})
      |> Enum.reject(&match?({_, nil}, &1))
      |> Map.new()

    events
    |> Enum.map(& &1.block_number)
    |> Enum.uniq()
    |> Enum.reject(&Map.has_key?(in_logs, &1))
    |> Enum.reduce_while({:ok, in_logs}, fn block, {:ok, known} ->
      case Rpc.block_timestamp(source.rpc_url, block, source.rpc_opts) do
        {:ok, timestamp} -> {:cont, {:ok, Map.put(known, block, timestamp)}}
        error -> {:halt, error}
      end
    end)
  end

  defp quantity("0x" <> hex) do
    case Integer.parse(hex, 16) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp quantity(_), do: nil

  defp row(event, chain_id, timestamps) do
    event
    |> Map.take([:tx_hash, :log_index, :address, :name, :block_number, :args])
    |> Map.merge(%{chain_id: chain_id, block_timestamp: timestamps[event.block_number]})
  end
end
