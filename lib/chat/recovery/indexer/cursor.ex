defmodule Chat.Recovery.Indexer.Cursor do
  @moduledoc """
  How far the events of one deployment (chain, contracts, start block) are
  indexed. Another deployment has its own cursor, so a changed address or
  `START_BLOCK` is indexed from its start and not from where the old one stopped.

  `indexed_block` is `nil` until the first range is read; `head_block` is the
  chain's head as last seen. Local only: in no Electric shape and no sync.
  """

  use Ecto.Schema

  @primary_key false

  schema "recovery_index_cursor" do
    field(:chain_id, :integer, primary_key: true)
    field(:secret_recovery_address, :string, primary_key: true)
    field(:key_registry_address, :string, primary_key: true)
    field(:start_block, :integer, primary_key: true)
    field(:indexed_block, :integer)
    field(:head_block, :integer)
  end

  @type t :: %__MODULE__{}
end
