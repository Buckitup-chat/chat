defmodule Custodian.Store.Share do
  @moduledoc """
  A share the custodian node holds, as the deposit's ECIES to the node key.
  Local only: in no Electric shape and no sync.

  `promoted` is the share of a secret's on-chain owner, one per secret.
  `staged` is a deposit made before the secret is on chain, one per depositor:
  anyone can claim a secret id, so claims must not displace each other.
  """

  use Ecto.Schema

  @primary_key false

  schema "recovery_node_shares" do
    field(:secret_id, :string, primary_key: true)
    field(:state, Ecto.Enum, values: [:staged, :promoted], primary_key: true)
    field(:depositor, :string, primary_key: true)
    field(:version, :integer)
    field(:share_ecies, :string)
    # A staged claim's age: `Custodian.Store.sweep_claims/0` drops it after a
    # day. A repost keeps it, so reposting does not extend a claim's life.
    field(:inserted_at, :utc_datetime)
  end

  @type t :: %__MODULE__{}
end
