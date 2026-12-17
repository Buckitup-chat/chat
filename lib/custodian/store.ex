defmodule Custodian.Store do
  @moduledoc """
  What a custodian node keeps in Postgres: the shares deposited with it and
  the nonces of the requests it accepted (`pq_recovery_services` § The rule: a
  node's shares never leave it).

  The store stays on the internal unit, whichever unit is `Default`. The node
  key is in AdminDB, a separate database on the same internal storage; either
  can be lost alone, and no share opens without the key. No Electric
  shape, publication or `Chat.Storage.Link` plan carries the tables, because
  links copy only the schemas of `Chat.Data.Shapes`.

  Secret ids and addresses are `0x` hex in either case, stored in lowercase.
  """

  import Ecto.Query

  alias Chat.Storage.Unit
  alias Chat.TimeKeeper
  alias Custodian.Store.Nonce
  alias Custodian.Store.Share

  # Raised together with the migration that changes the tables
  @format 1

  # How long a signed request stays valid, as in the TypeScript node
  @window 300

  # How far ahead of this node's clock a request's `ts` may be
  @skew 30

  # How long a staged claim waits for its secret to reach the chain, as the
  # TypeScript node's `CLAIM_TTL_MS`
  @claim_ttl 24 * 60 * 60

  @doc """
  Whether this code can use the store. Call it before the node starts.

  An older format is `:not_migrated`: this code's migrations have not run yet.
  Migrations only go forward, so an older node can meet a store a newer one has
  migrated, a newer format. It must not touch it, nor a store without a format.
  """
  @spec check_format() :: :ok | {:error, :not_migrated | {:store_format, integer() | nil}}
  def check_format do
    from(m in "recovery_node_meta", select: m.store_format)
    |> repo().one()
    |> case do
      @format -> :ok
      older when is_integer(older) and older < @format -> {:error, :not_migrated}
      other -> {:error, {:store_format, other}}
    end
  end

  # Shares

  @doc "The promoted share of `secret_id`, or `nil`. A staged claim is not a holding."
  @spec holding(String.t()) :: Share.t() | nil
  def holding(secret_id) do
    secret_id
    |> String.downcase()
    |> promoted()
    |> repo().one()
  end

  @doc "Whether claims are staged for `secret_id`, waiting for the chain to name its owner."
  @spec claims?(String.t()) :: boolean()
  def claims?(secret_id), do: secret_id |> String.downcase() |> staged() |> repo().exists?()

  @doc "How many secrets the node holds a promoted share of."
  @spec holdings_count() :: non_neg_integer()
  def holdings_count,
    do: from(s in Share, where: s.state == :promoted) |> repo().aggregate(:count)

  @doc """
  Stores the share deposited by the on-chain `owner` of the secret, in place of
  the one held and of every claim staged for it.

  Refused if the node holds a newer version, promoted or staged by this owner.
  """
  @spec put(String.t(), integer(), String.t(), String.t()) :: :ok | {:error, :stale_version}
  def put(secret_id, version, share_ecies, owner) do
    share = build(secret_id, :promoted, version, share_ecies, owner)

    locked(share.secret_id, fn repo ->
      share.secret_id
      |> promoted()
      |> or_where([s], s.secret_id == ^share.secret_id and s.depositor == ^share.depositor)
      |> newer?(version, repo)
      |> if(do: {:error, :stale_version}, else: replace_all(share, repo))
    end)
  end

  @doc """
  Files a share for a secret that is not on chain yet under its `depositor`,
  in place of that depositor's earlier claim unless that is a newer version.
  """
  @spec stage(String.t(), integer(), String.t(), String.t()) :: :ok | {:error, :stale_version}
  def stage(secret_id, version, share_ecies, depositor) do
    share = build(secret_id, :staged, version, share_ecies, depositor)

    locked(share.secret_id, fn repo ->
      share.secret_id
      |> staged()
      |> where([s], s.depositor == ^share.depositor)
      |> newer?(version, repo)
      |> if(do: {:error, :stale_version}, else: upsert_claim(share, repo))
    end)
  end

  defp upsert_claim(share, repo) do
    repo.insert!(share,
      on_conflict: {:replace, [:version, :share_ecies]},
      conflict_target: [:secret_id, :state, :depositor]
    )

    :ok
  end

  @doc """
  Settles the claims staged for `secret_id` once the chain names its `owner`:
  the owner's becomes the promoted share, the others are dropped.

  `:no_claim` if the owner staged none, `:stale_version` if a newer share is
  already promoted. The claims are gone either way.
  """
  @spec promote(String.t(), String.t()) :: :ok | {:error, :no_claim | :stale_version}
  def promote(secret_id, owner) do
    secret_id = String.downcase(secret_id)
    owner = String.downcase(owner)

    locked(secret_id, fn repo ->
      {_count, claims} = secret_id |> staged() |> select([s], s) |> repo.delete_all()

      with %Share{} = claim <- Enum.find(claims, &(&1.depositor == owner)),
           {:newer, false} <- {:newer, secret_id |> promoted() |> newer?(claim.version, repo)} do
        replace_all(%{claim | state: :promoted}, repo)
      else
        nil -> {:error, :no_claim}
        {:newer, true} -> {:error, :stale_version}
      end
    end)
  end

  # Nonces

  @doc """
  Spends the nonce of a request signed at `ts` (unix seconds).

  `:stale` and `:future` refuse a `ts` outside the window, `:used` a nonce
  spent before, also before a restart. A `ts` up to #{@skew} s ahead of this
  node's clock is in the window. Nonces whose `ts` left the window are swept,
  and the store keeps the highest cutoff it swept below: a `ts` under it is
  `:stale`, also after a restart with an earlier clock.
  """
  @spec claim_nonce(String.t(), integer()) :: :ok | {:error, :stale | :future | :used}
  def claim_nonce(nonce, ts) do
    # Checked again after the insert: if `ts` left the window in between, the
    # nonce may have been swept, and this would be its replay.
    with :ok <- check_window(ts),
         :ok <- insert_nonce(nonce, ts),
         :ok <- check_window(ts),
         :ok <- sweep_nonces() do
      sweep_claims()
    end
  end

  @doc """
  Drops the claims staged more than a day ago whose secret has not reached the
  chain, as the TypeScript node's `dropExpired`. A promoted share stays. Runs
  with every spent nonce, so every accepted deposit and release sweeps.

  Goes by `TimeKeeper`, which a client can push ahead until #1039 is fixed: a
  claim can then be swept early.
  """
  @spec sweep_claims() :: :ok
  def sweep_claims do
    oldest = TimeKeeper.now() |> DateTime.add(-@claim_ttl)

    from(s in Share, where: s.state == :staged and s.inserted_at < ^oldest)
    |> repo().delete_all()

    :ok
  end

  @doc """
  Gives back the nonce of a request signed at `ts` that the node could not
  answer (`503`), so the client may send it again. A nonce already swept stays
  gone: its `ts` is out of the window anyway.
  """
  @spec release_nonce(String.t(), integer()) :: :ok
  def release_nonce(nonce, ts) do
    from(n in Nonce, where: n.nonce == ^nonce and n.ts == ^ts) |> repo().delete_all()

    :ok
  end

  @doc """
  Whether a request signed at `ts` is in the window `claim_nonce/2` accepts.
  Lets a request be refused before it costs a chain read; `claim_nonce/2`
  checks again.
  """
  @spec check_window(integer()) :: :ok | {:error, :stale | :future}
  def check_window(ts) do
    age = TimeKeeper.now_unix() - ts

    cond do
      age < -@skew -> {:error, :future}
      age > @window -> {:error, :stale}
      ts < swept_before() -> {:error, :stale}
      true -> :ok
    end
  end

  defp swept_before,
    do: from(m in "recovery_node_meta", select: m.swept_before) |> repo().one()

  defp insert_nonce(nonce, ts) do
    case repo().insert_all(Nonce, [%{nonce: nonce, ts: ts}], on_conflict: :nothing) do
      {1, _} -> :ok
      {0, _} -> {:error, :used}
    end
  end

  # The cutoff rises with the sweep, so a swept nonce never looks unspent
  defp sweep_nonces do
    oldest = TimeKeeper.now_unix() - @window
    repo = repo()

    {:ok, :ok} =
      repo.transaction(fn ->
        from(n in Nonce, where: n.ts < ^oldest) |> repo.delete_all()

        repo.query!(
          "UPDATE recovery_node_meta SET swept_before = GREATEST(swept_before, $1)",
          [oldest]
        )

        :ok
      end)

    :ok
  end

  # Shared

  defp build(secret_id, state, version, share_ecies, depositor) do
    %Share{
      secret_id: String.downcase(secret_id),
      state: state,
      depositor: String.downcase(depositor),
      version: version,
      share_ecies: share_ecies,
      inserted_at: TimeKeeper.now()
    }
  end

  defp promoted(secret_id),
    do: from(s in Share, where: s.secret_id == ^secret_id and s.state == :promoted)

  defp staged(secret_id),
    do: from(s in Share, where: s.secret_id == ^secret_id and s.state == :staged)

  defp newer?(query, version, repo),
    do: query |> where([s], s.version > ^version) |> repo.exists?()

  defp replace_all(%Share{secret_id: secret_id} = share, repo) do
    from(s in Share, where: s.secret_id == ^secret_id) |> repo.delete_all()
    repo.insert!(share)

    :ok
  end

  # One writer per secret: the version check and the write that follows must not
  # interleave.
  defp locked(secret_id, fun) do
    repo = repo()

    {:ok, result} =
      repo.transaction(fn ->
        repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [secret_id])
        fun.(repo)
      end)

    result
  end

  defp repo, do: Unit.internal() |> Unit.repo()
end
