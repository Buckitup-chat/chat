defmodule Custodian.Store.Claims do
  @moduledoc """
  The limits on the claims a custodian node stages for secrets not on chain
  yet, for `Custodian.Store`, as the TypeScript node's (`putClaim` and
  `dropExpired` in `backitup-node` `src/store.ts`).

  Overflow is refused, never evicted: eviction could not tell a squatter from
  an owner who had already deposited.
  """

  import Ecto.Query

  alias Custodian.Host
  alias Custodian.Store.Share

  # `CLAIM_TTL_MS`: how long a staged claim waits for its secret to reach the chain
  @ttl 24 * 60 * 60

  # `MAX_CLAIMS_PER_ID`: the claims staged for one secret id
  @per_id 8

  # `MAX_CLAIM_IDS_PER_SIGNER`: the secret ids one depositor has claims staged for
  @ids_per_depositor 64

  # `MAX_CLAIM_IDS`: the secret ids the node has claims staged for
  @ids 512

  @doc "Drops the claims staged more than a day ago. A promoted share stays."
  @spec sweep(Ecto.Repo.t()) :: :ok
  def sweep(repo) do
    oldest = Host.now() |> DateTime.add(-@ttl)

    staged()
    |> where([s], s.inserted_at < ^oldest)
    |> repo.delete_all()

    :ok
  end

  @doc """
  Whether the claim `share` fits under the caps, which claims made for another
  node key do not fill. A repost of the depositor's own claim always does; a new
  one is refused when its secret id has #{@per_id} claims, its depositor has
  claims for #{@ids_per_depositor} ids, or it would be the node's #{@ids + 1}th id.
  """
  @spec room(Share.t(), Ecto.Repo.t()) :: :ok | {:error, :too_many_claims}
  def room(%Share{secret_id: secret_id, depositor: depositor} = share, repo) do
    node_claims = staged() |> where([s], s.node_id == ^share.node_id)
    claims = node_claims |> where([s], s.secret_id == ^secret_id)
    by_depositor = node_claims |> where([s], s.depositor == ^depositor)

    cond do
      claims |> where([s], s.depositor == ^depositor) |> repo.exists?() -> :ok
      repo.aggregate(claims, :count) >= @per_id -> {:error, :too_many_claims}
      ids(by_depositor, repo) >= @ids_per_depositor -> {:error, :too_many_claims}
      not repo.exists?(claims) and ids(node_claims, repo) >= @ids -> {:error, :too_many_claims}
      true -> :ok
    end
  end

  defp staged, do: from(s in Share, where: s.state == :staged)

  defp ids(query, repo),
    do: query |> select([s], count(s.secret_id, :distinct)) |> repo.one()
end
