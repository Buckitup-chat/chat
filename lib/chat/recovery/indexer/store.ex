defmodule Chat.Recovery.Indexer.Store do
  @moduledoc """
  The indexer's Postgres tables: decoded events and the cursor of each
  deployment.

  Takes the repo as an argument: a pass must read and write one database even
  if the Default storage unit switches in the middle of it.
  """

  import Ecto.Query, only: [where: 3]

  alias Chat.Recovery.Indexer.Cursor
  alias Chat.Recovery.Indexer.IndexedEvent

  @typedoc "What a cursor belongs to; addresses in lowercase"
  @type deployment :: %{
          chain_id: pos_integer(),
          secret_recovery_address: String.t(),
          key_registry_address: String.t(),
          start_block: pos_integer()
        }

  @cursor_key [:chain_id, :secret_recovery_address, :key_registry_address, :start_block]

  # Postgres takes 65535 parameters a query, a row has 8
  @insert_batch 1_000

  @spec cursor(module(), deployment()) :: Cursor.t() | nil
  def cursor(repo, deployment), do: repo.get_by(Cursor, deployment)

  @doc """
  Whether any range of these contracts' events was ever indexed, from whatever
  start block: changing `START_BLOCK` does not unindex what is there.
  """
  @spec indexed?(module(), %{
          :chain_id => pos_integer(),
          :secret_recovery_address => String.t(),
          :key_registry_address => String.t(),
          optional(atom()) => term()
        }) :: boolean()
  def indexed?(repo, contracts) do
    Cursor
    |> where([c], c.chain_id == ^contracts.chain_id)
    |> where([c], c.secret_recovery_address == ^contracts.secret_recovery_address)
    |> where([c], c.key_registry_address == ^contracts.key_registry_address)
    |> where([c], not is_nil(c.indexed_block))
    |> repo.exists?()
  end

  @doc """
  Replaces the deployment's events in the block `range` by `events` (rows of
  `IndexedEvent`) and moves the cursor to the range's last block, or neither.
  Replacing, not adding: a re-read range drops what a reorg moved or removed.
  """
  @spec save(module(), deployment(), [map()], Range.t(), non_neg_integer()) :: :ok
  def save(repo, deployment, events, first..indexed_block//_, head_block) do
    addresses = [deployment.secret_recovery_address, deployment.key_registry_address]

    {:ok, _} =
      repo.transaction(fn ->
        IndexedEvent
        |> where([e], e.chain_id == ^deployment.chain_id and e.address in ^addresses)
        |> where([e], e.block_number >= ^first and e.block_number <= ^indexed_block)
        |> repo.delete_all()

        events
        |> Enum.chunk_every(@insert_batch)
        |> Enum.each(&repo.insert_all(IndexedEvent, &1, on_conflict: :nothing))

        put_cursor(repo, deployment, indexed_block: indexed_block, head_block: head_block)
      end)

    :ok
  end

  @doc "Notes the chain's head when there was no block to index"
  @spec saw_head(module(), deployment(), non_neg_integer()) :: :ok
  def saw_head(repo, deployment, head_block) do
    put_cursor(repo, deployment, head_block: head_block)
    :ok
  end

  defp put_cursor(repo, deployment, fields) do
    Cursor
    |> struct!(deployment)
    |> struct!(fields)
    |> repo.insert!(on_conflict: {:replace, Keyword.keys(fields)}, conflict_target: @cursor_key)
  end
end
