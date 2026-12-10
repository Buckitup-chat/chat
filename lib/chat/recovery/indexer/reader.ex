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

  @type source :: %{
          deployment: Store.deployment(),
          rpc_url: String.t(),
          rpc_opts: keyword(),
          reorg_depth: non_neg_integer()
        }

  @doc """
  Reads the next range into `repo`. With `rewind?` it starts `reorg_depth`
  blocks before the cursor, though never before the start block.

  `:idle` when there is no block to read yet, `:behind` when more are left
  after this range, `:caught_up` when none are.
  """
  @spec pass(module(), source(), boolean()) ::
          {:ok, :idle | :behind | :caught_up} | Rpc.error()
  def pass(repo, source, rewind?) do
    with {:ok, head} <- Rpc.block_number(source.rpc_url, source.rpc_opts) do
      from = repo |> Store.cursor(source.deployment) |> next_block(source, rewind?)
      last = head - @blocks_behind

      if from > last do
        Store.saw_head(repo, source.deployment, head)
        {:ok, :idle}
      else
        index(repo, source, from..last, head)
      end
    end
  end

  defp index(repo, source, from..last//_, head) do
    to = min(from + @max_range - 1, last)

    with {:ok, events} <- read(source, from..to) do
      Store.save(repo, source.deployment, events, to, head)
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
         {:ok, timestamps} <- timestamps(source, events) do
      {:ok, Enum.map(events, &row(&1, source.deployment.chain_id, timestamps))}
    end
  end

  # An answer that is not a list of logs is an RPC fault, not an empty range
  defp get_logs(%{deployment: deployment} = source, range) do
    addresses = [deployment.secret_recovery_address, deployment.key_registry_address]

    with {:ok, logs} <- Rpc.get_logs(source.rpc_url, range, addresses, [], source.rpc_opts) do
      if is_list(logs) and Enum.all?(logs, &log?/1),
        do: {:ok, logs},
        else: {:error, :unreachable}
    end
  end

  defp log?(log), do: match?(%{"topics" => [_ | _], "data" => "0x" <> _}, log)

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

  defp timestamps(source, events) do
    events
    |> Enum.map(& &1.block_number)
    |> Enum.uniq()
    |> Enum.reduce_while({:ok, %{}}, fn block, {:ok, known} ->
      case Rpc.block_timestamp(source.rpc_url, block, source.rpc_opts) do
        {:ok, timestamp} -> {:cont, {:ok, Map.put(known, block, timestamp)}}
        error -> {:halt, error}
      end
    end)
  end

  defp row(event, chain_id, timestamps) do
    event
    |> Map.take([:tx_hash, :log_index, :address, :name, :block_number, :args])
    |> Map.merge(%{chain_id: chain_id, block_timestamp: timestamps[event.block_number]})
  end
end
