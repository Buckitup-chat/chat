defmodule Chat.Recovery.ReadApi.Events do
  @moduledoc """
  Queries over the indexed events of one deployment.

  The table may hold events of other chains and contracts, from before the
  configuration changed; every query here leaves them out.
  """

  import Ecto.Query

  alias Chat.Recovery.Indexer.IndexedEvent

  @typedoc "Whose events to read; addresses in lowercase"
  @type contracts :: %{
          chain_id: pos_integer(),
          secret_recovery_address: String.t(),
          key_registry_address: String.t()
        }

  @doc "Ids of the secrets `owner` added, the newest first"
  @spec secret_ids(module(), contracts(), String.t()) :: [String.t()]
  def secret_ids(repo, contracts, owner) do
    contracts
    |> of(:secret_recovery_address)
    |> where([e], e.name == "SecretAdded" and fragment("? ->> 'owner'", e.args) == ^owner)
    |> newest_first()
    |> select([e], fragment("? ->> 'id'", e.args))
    |> repo.all()
  end

  @doc "All events of the secrets `ids` in chain order, by secret id"
  @spec of_secrets(module(), contracts(), [String.t()]) :: %{String.t() => [IndexedEvent.t()]}
  def of_secrets(repo, contracts, ids) do
    contracts
    |> of(:secret_recovery_address)
    |> where([e], fragment("? ->> 'id'", e.args) in ^ids)
    |> order_by([e], asc: e.block_number, asc: e.log_index)
    |> repo.all()
    |> Enum.group_by(& &1.args["id"])
  end

  @doc "The last meta-address `wallet` registered for `scheme` (a decimal string)"
  @spec meta_address(module(), contracts(), String.t(), String.t()) :: IndexedEvent.t() | nil
  def meta_address(repo, contracts, wallet, scheme) do
    contracts
    |> of(:key_registry_address)
    |> where([e], e.name == "StealthMetaAddressSet")
    |> where([e], fragment("? ->> 'registrant'", e.args) == ^wallet)
    |> where([e], fragment("? ->> 'scheme'", e.args) == ^scheme)
    |> newest_first()
    |> limit(1)
    |> repo.one()
  end

  @doc "The newest `limit` events of both contracts, of one secret and/or name if given"
  @spec latest(module(), contracts(), String.t() | nil, String.t() | nil, pos_integer()) ::
          [IndexedEvent.t()]
  def latest(repo, contracts, id, name, limit) do
    addresses = [contracts.secret_recovery_address, contracts.key_registry_address]

    IndexedEvent
    |> where([e], e.chain_id == ^contracts.chain_id and e.address in ^addresses)
    |> then(&if(id, do: where(&1, [e], fragment("? ->> 'id'", e.args) == ^id), else: &1))
    |> then(&if(name, do: where(&1, [e], e.name == ^name), else: &1))
    |> newest_first()
    |> limit(^limit)
    |> repo.all()
  end

  defp of(contracts, contract) do
    address = Map.fetch!(contracts, contract)

    where(IndexedEvent, [e], e.chain_id == ^contracts.chain_id and e.address == ^address)
  end

  defp newest_first(query), do: order_by(query, [e], desc: e.block_number, desc: e.log_index)
end
