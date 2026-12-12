defmodule Chat.Recovery.Indexer.IndexedEvent do
  @moduledoc """
  A contract event as indexed from the chain. `args` are the decoded arguments
  by snake_case name; integers stay JSON numbers, also above 64 bits.
  Local only: in no Electric shape and no sync.
  """

  use Ecto.Schema

  @primary_key false

  schema "recovery_events" do
    field(:chain_id, :integer, primary_key: true)
    field(:tx_hash, :string, primary_key: true)
    field(:log_index, :integer, primary_key: true)
    field(:address, :string)
    field(:name, :string)
    field(:block_number, :integer)
    field(:block_timestamp, :integer)
    field(:args, :map)
  end

  @type t :: %__MODULE__{}
end
