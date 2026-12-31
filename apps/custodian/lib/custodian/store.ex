defmodule Custodian.Store do
  @moduledoc """
  What a custodian node keeps in Postgres: the shares deposited with it and
  the nonces of the requests it accepted (`pq_recovery_services` § The rule: a
  node's shares never leave it).

  The tables are in the host's repo (`Custodian.Host`) and must stay on it alone:
  the host keeps them out of its sync and backups. The key is in the
  `Custodian.KeyStore`, apart from them.

  A share is the node's only if it was made for its present key, so each names
  that key's node id. A node that lost its key keeps the older shares, which it
  cannot open, but does not hold, count or replace them.

  Secret ids and addresses are `0x` hex in either case, stored in lowercase.

  Staged claims expire by the host's clock. In chat a client can push it ahead
  until #1039 is fixed: a clock pushed ahead can expire claims early.
  """

  import Ecto.Query

  alias Custodian.Host
  alias Custodian.KeyStore
  alias Custodian.Store.Claims
  alias Custodian.Store.NodeKey
  alias Custodian.Store.Nonces
  alias Custodian.Store.Share

  # Raised together with the migration that changes the tables
  @format 2

  @typedoc "A request's nonce and the `ts` it was signed at"
  @type nonce :: {String.t(), integer()}
  @type nonce_refusal :: :stale | :future | :used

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

  @doc """
  Names the node key on the shares stored before they had one, see
  `Custodian.Store.NodeKey`. Call it once the node has its key, before it serves.
  """
  @spec label_shares() :: :ok
  def label_shares, do: NodeKey.label_shares(repo())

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

  @doc "Whether the store has any share, staged claims and those of another node key included"
  @spec any_share?() :: boolean()
  def any_share?, do: repo().exists?(Share)

  @doc "How many secrets the node holds a promoted share of."
  @spec holdings_count() :: non_neg_integer()
  def holdings_count,
    do: own() |> where([s], s.state == :promoted) |> repo().aggregate(:count)

  @doc """
  Stores the share deposited by the on-chain `owner` of the secret, in place of
  the one held and of every claim staged for it.

  Spends the request's nonce in the same transaction, so a write that fails
  gives it back; `:used`, `:stale` and `:future` as `claim_nonce/2`. Refused if
  the node holds a newer version, promoted or staged by this owner: the nonce
  stays spent.
  """
  @spec put(String.t(), integer(), String.t(), String.t(), nonce()) ::
          :ok | {:error, :stale_version | nonce_refusal()}
  def put(secret_id, version, share_ecies, owner, {nonce, ts}) do
    share = build(secret_id, :promoted, version, share_ecies, owner)

    held =
      share.secret_id
      |> own()
      |> where([s], s.state == :promoted or s.depositor == ^share.depositor)

    share.secret_id
    |> locked(fn repo ->
      with :ok <- Nonces.spend(nonce, ts, repo),
           {:newer, false} <- {:newer, newer?(held, version, repo)} do
        replace_all(share, repo)
      else
        {:newer, true} -> {:error, :stale_version}
        refused -> refused
      end
    end)
    |> tap(fn _ -> sweep() end)
  end

  @doc """
  Files a share for a secret that is not on chain yet under its `depositor`,
  in place of that depositor's earlier claim unless that is a newer version.

  Spends the nonce as `put/5` does, then drops the expired claims and refuses
  a new claim over the caps (`Custodian.Store.Claims`) as `:too_many_claims`.
  A repost keeps the claim's `inserted_at`, so it does not restart its day.
  """
  @spec stage(String.t(), integer(), String.t(), String.t(), nonce()) ::
          :ok | {:error, :stale_version | :too_many_claims | nonce_refusal()}
  def stage(secret_id, version, share_ecies, depositor, {nonce, ts}) do
    share = build(secret_id, :staged, version, share_ecies, depositor)
    own_claim = share.secret_id |> staged() |> where([s], s.depositor == ^share.depositor)

    share.secret_id
    |> locked(fn repo ->
      with :ok <- Nonces.spend(nonce, ts, repo),
           :ok <- Claims.sweep(repo),
           :ok <- Claims.room(share, repo),
           {:newer, false} <- {:newer, newer?(own_claim, version, repo)} do
        upsert_claim(share, repo)
      else
        {:newer, true} -> {:error, :stale_version}
        refused -> refused
      end
    end)
    |> tap(fn _ -> sweep() end)
  end

  defp upsert_claim(share, repo) do
    repo.insert!(share,
      on_conflict: {:replace, [:version, :share_ecies]},
      conflict_target: [:secret_id, :state, :depositor, :node_id]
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
  spent before, also before a restart. A `ts` up to #{Nonces.skew()} s ahead of
  this node's clock is in the window. Nonces whose `ts` left the window are
  swept, and the store keeps the highest cutoff it swept below: a `ts` under it
  is `:stale`, also after a restart with an earlier clock.
  """
  @spec claim_nonce(String.t(), integer()) :: :ok | {:error, nonce_refusal()}
  def claim_nonce(nonce, ts) do
    with :ok <- Nonces.spend(nonce, ts, repo()), do: sweep()
  end

  @doc """
  Drops the claims staged more than a day ago whose secret has not reached the
  chain, as the TypeScript node's `dropExpired`. A promoted share stays. Runs
  with every spent nonce, so every accepted deposit and release sweeps.
  """
  @spec sweep_claims() :: :ok
  def sweep_claims, do: Claims.sweep(repo())

  @doc """
  Gives back the nonce of a request signed at `ts` that the node could not
  answer (`503`), so the client may send it again. A nonce already swept stays
  gone: its `ts` is out of the window anyway.
  """
  @spec release_nonce(String.t(), integer()) :: :ok
  def release_nonce(nonce, ts), do: Nonces.release(nonce, ts, repo())

  @doc """
  Whether a request signed at `ts` is in the window `claim_nonce/2` accepts.
  Lets a request be refused before it costs a chain read; `claim_nonce/2`
  checks again.
  """
  @spec check_window(integer()) :: :ok | {:error, :stale | :future}
  def check_window(ts), do: Nonces.check_window(ts, repo())

  defp sweep do
    repo = repo()

    with :ok <- Nonces.sweep(repo), do: Claims.sweep(repo)
  end

  # Shared

  defp build(secret_id, state, version, share_ecies, depositor) do
    %Share{
      secret_id: String.downcase(secret_id),
      state: state,
      depositor: String.downcase(depositor),
      node_id: KeyStore.id(),
      version: version,
      share_ecies: share_ecies,
      inserted_at: Host.now()
    }
  end

  # Every read and write of shares starts here: those of another key are not the node's
  defp own, do: from(s in Share, where: s.node_id == ^KeyStore.id())
  defp own(secret_id), do: own() |> where([s], s.secret_id == ^secret_id)

  defp promoted(secret_id), do: secret_id |> own() |> where([s], s.state == :promoted)
  defp staged(secret_id), do: secret_id |> own() |> where([s], s.state == :staged)

  defp newer?(query, version, repo),
    do: query |> where([s], s.version > ^version) |> repo.exists?()

  defp replace_all(%Share{secret_id: secret_id} = share, repo) do
    secret_id |> own() |> repo.delete_all()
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

  defp repo, do: Host.repo()
end
