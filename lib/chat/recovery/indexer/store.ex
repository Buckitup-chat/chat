defmodule Chat.Recovery.Indexer.Store do
  @moduledoc """
  The indexer's Postgres tables: decoded events and the cursor of each
  deployment.

  Takes the repo as an argument: a pass must read and write one database even
  if the Default storage unit switches in the middle of it.
  """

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

  @doc "Stores `events` (rows of `IndexedEvent`) and moves the cursor to `indexed_block`, or neither."
  @spec save(module(), deployment(), [map()], non_neg_integer(), non_neg_integer()) :: :ok
  def save(repo, deployment, events, indexed_block, head_block) do
    {:ok, _} =
      repo.transaction(fn ->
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
