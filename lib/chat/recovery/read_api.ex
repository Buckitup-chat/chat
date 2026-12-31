defmodule Chat.Recovery.ReadApi do
  @moduledoc """
  What this server's index says about secrets, guardians and recovery rounds
  (`pq_recovery_services` § Indexer and read API), in the TypeScript read API's
  terms.

  Answers come from the indexed events alone, so they also come while the
  indexer is stopped, and are as old as `health/0` says. Nothing derived is
  stored: the index is folded on each read. The exception is `share/3`: an
  encrypted share is in no event, so it is read from the contract.

  An id or address of the wrong form is one that nothing is indexed under.
  Every function answers `{:error, :not_configured}` without a chain and both
  contract addresses, and those that read the index `{:error, :not_indexed}`
  until something was indexed: an empty index would look like no secret. During
  the first catch-up the answers are partial; `health/0` says how far it is.
  Alerts are not given out of a partial index: `alerts/1`.
  """

  alias Chat.Db
  alias Chat.Recovery.Alerts
  alias Chat.Recovery.Config
  alias Chat.Recovery.Indexer
  alias Chat.Recovery.Indexer.CaughtUp
  alias Chat.Recovery.Indexer.Store
  alias Chat.Recovery.ReadApi.Events
  alias Chat.Recovery.ReadApi.Secret
  alias Chat.Recovery.ReadApi.View
  alias Chat.TimeKeeper
  alias RecoveryCore.Eth.Abi
  alias RecoveryCore.Eth.Revert
  alias RecoveryCore.Eth.Rpc

  @max_events 500
  @default_events 100

  # The indexer passes every 10 s: older than this, it cannot reach the chain
  @max_pass_age 60

  @type error ::
          {:error,
           :not_configured
           | :not_indexed
           | :catching_up
           | :not_found
           | :unreachable
           | :bad_answer}

  @doc "The secrets `owner` added, the newest first"
  @spec secrets(String.t()) :: {:ok, [map()]} | error()
  def secrets(owner) do
    with {:ok, repo, contracts} <- index() do
      now = TimeKeeper.now_unix()

      repo
      |> owned_secrets(contracts, owner)
      |> Enum.map(&View.secret(&1, contracts.chain_id, now))
      |> then(&{:ok, &1})
    end
  end

  @doc """
  Alerts of the live rounds on the secrets `owner` added (`Chat.Recovery.Alerts`).

  `:catching_up` unless the index was up to the chain's head lately
  (`Chat.Recovery.Indexer.CaughtUp`): a round it shows live may be long over.
  """
  @spec alerts(String.t()) :: {:ok, [map()]} | error()
  def alerts(owner) do
    with {:ok, repo, contracts} <- index(),
         {:caught_up, true} <- {:caught_up, CaughtUp.recent?(repo)} do
      now = TimeKeeper.now_unix()
      %{chain_id: chain_id, secret_recovery_address: contract} = contracts

      repo
      |> owned_secrets(contracts, owner)
      |> Enum.flat_map(&Alerts.of_secret(&1, chain_id, contract, now))
      |> then(&{:ok, &1})
    else
      {:caught_up, false} -> {:error, :catching_up}
      {:error, _} = error -> error
    end
  end

  @doc "Whether alerts are held back until the index catches up"
  @spec alerts_held?() :: boolean()
  def alerts_held?, do: not CaughtUp.recent?(Db.repo())

  @spec secret(String.t()) :: {:ok, map()} | error()
  def secret(id) do
    with {:ok, repo, contracts} <- index(),
         {:ok, secret} <- find(repo, contracts, id),
         do: {:ok, View.secret(secret, contracts.chain_id, TimeKeeper.now_unix())}
  end

  @doc "Share records of every version of a secret, none for an unknown one"
  @spec guardians(String.t()) :: {:ok, [map()]} | error()
  def guardians(id) do
    with {:ok, repo, contracts} <- index() do
      repo
      |> events_of(contracts, id)
      |> Enum.flat_map(&if(&1.name == "GuardianShareSet", do: [View.guardian(&1)], else: []))
      # The last one in chain order stays
      |> Map.new(&{{&1.version, &1.stealthAddress}, &1})
      |> Enum.sort()
      |> Enum.map(fn {_key, guardian} -> guardian end)
      |> then(&{:ok, &1})
    end
  end

  @spec round_state(String.t()) :: {:ok, map()} | error()
  def round_state(id) do
    with {:ok, repo, contracts} <- index(),
         {:ok, secret} <- find(repo, contracts, id),
         do: {:ok, %{roundState: View.round_state(secret, TimeKeeper.now_unix())}}
  end

  @doc """
  Whether `account` may decrypt as far as the index knows. What releases a
  share must ask the contract: a round closed since is not seen here.
  """
  @spec can_decrypt(String.t(), String.t()) :: {:ok, map()} | error()
  def can_decrypt(id, account) do
    with {:ok, repo, contracts} <- index(),
         {:ok, secret} <- find(repo, contracts, id) do
      allowed? = Secret.can_decrypt?(secret, normalize(account), TimeKeeper.now_unix())
      {:ok, %{canDecrypt: allowed?}}
    else
      {:error, :not_found} -> {:ok, %{canDecrypt: false}}
      {:error, _} = error -> error
    end
  end

  @doc """
  The encrypted share of the secret's current version, from the contract:
  `:not_found` when the contract knows no such secret, `:unreachable` while the
  RPC is or none is configured, `:bad_answer` when it answers nonsense or the
  call reverts for another reason, as at an address of another contract.
  """
  @spec share(String.t(), String.t(), keyword()) :: {:ok, map()} | error()
  def share(id, stealth_address, rpc_opts \\ []) do
    with {:ok, contracts} <- contracts(),
         "" <> url <- Config.rpc_url() || {:error, :unreachable},
         data =
           Abi.encode_call(:secret_recovery, "getShare", [
             normalize(id),
             normalize(stealth_address)
           ]),
         {:ok, result} <-
           Rpc.call(url, contracts.secret_recovery_address, data, "latest", rpc_opts),
         {:ok, share} <- Abi.decode_result(:secret_recovery, "getShare", 2, result) do
      {:ok,
       %{
         ephemeralPubKey: share.ephemeral_pub_key,
         shareEncrypted: share.share_encrypted,
         shareHash: share.share_hash
       }}
    else
      {:error, {:rpc, code, message, data}} -> {:error, Revert.classify(code, message, data)}
      {:error, :malformed} -> {:error, :bad_answer}
      {:error, _} = error -> error
    end
  end

  @spec meta_address(String.t(), String.t()) :: {:ok, map()} | error()
  def meta_address(wallet, scheme) do
    with {:ok, repo, contracts} <- index() do
      case Events.meta_address(repo, contracts, normalize(wallet), normalize(scheme)) do
        nil -> {:error, :not_found}
        event -> {:ok, View.meta_address(event)}
      end
    end
  end

  @doc "Raw events, the newest first. `filters`: `:id`, `:name`, `:limit` (#{@default_events}, at most #{@max_events})"
  @spec events(keyword()) :: {:ok, [map()]} | error()
  def events(filters) do
    %{id: id, name: name, limit: limit} = Enum.into(filters, %{id: nil, name: nil, limit: nil})
    id = id && normalize(id)
    name = name && without_nul(name)
    limit = min(limit || @default_events, @max_events)

    with {:ok, repo, contracts} <- index() do
      repo
      |> Events.latest(contracts, id, name, limit)
      |> View.events()
      |> then(&{:ok, &1})
    end
  end

  @doc """
  Always answers, also without a database. `ok` means that the database answers
  and that the indexer runs and read the chain in the last #{@max_pass_age} seconds. It may
  still be catching up: `indexed_block` and `head_block`, the stored ones, tell.
  `indexing` only says that its process runs. The dispatcher is the relayer's,
  which this server does not run.
  """
  @spec health() :: map()
  def health do
    {db_ok?, status} = index_status()
    {last_pass_age, index} = Map.pop!(status, :last_pass_age)
    current? = db_ok? and index.indexing and last_pass_age in 0..@max_pass_age

    %{
      status: if(current?, do: "ok", else: "degraded"),
      chainId: Config.chain_id(),
      head: index.head_block,
      dispatcher: nil,
      dispatcherBalance: nil,
      db: %{ok: db_ok?, state: if(db_ok?, do: "connected", else: "disconnected")}
    }
    |> Map.merge(index)
  end

  # `Indexer.status/0` answers the same with the database down as with nothing
  # indexed yet, so the database is asked on its own
  defp index_status do
    Db.repo().query!("SELECT 1")
    {true, Indexer.status()}
  rescue
    _ -> {false, unknown_status()}
  catch
    :exit, _ -> {false, unknown_status()}
  end

  defp unknown_status do
    %{
      indexing: Process.whereis(Indexer) != nil,
      indexed_block: nil,
      head_block: nil,
      last_pass_age: nil
    }
  end

  defp find(repo, contracts, id) do
    case repo |> events_of(contracts, id) |> Secret.project() do
      nil -> {:error, :not_found}
      secret -> {:ok, secret}
    end
  end

  defp events_of(repo, contracts, id) do
    id = normalize(id)

    repo
    |> Events.of_secrets(contracts, [id])
    |> Map.get(id, [])
  end

  # The repo is resolved once: what is checked is what is read, also when the
  # Default storage unit switches in between
  defp index do
    with {:ok, contracts} <- contracts(),
         repo = Db.repo(),
         {:indexed, true} <- {:indexed, Store.indexed?(repo, contracts)} do
      {:ok, repo, contracts}
    else
      {:indexed, false} -> {:error, :not_indexed}
      {:error, _} = error -> error
    end
  end

  defp contracts do
    with chain_id when is_integer(chain_id) <- Config.chain_id(),
         "" <> secret_recovery <- Config.secret_recovery_address(),
         "" <> key_registry <- Config.key_registry_address() do
      {:ok,
       %{
         chain_id: chain_id,
         secret_recovery_address: String.downcase(secret_recovery),
         key_registry_address: String.downcase(key_registry)
       }}
    else
      nil -> {:error, :not_configured}
    end
  end

  # The secrets `owner` added and still owns, projected from their events
  defp owned_secrets(repo, contracts, owner) do
    owner = normalize(owner)
    # A transaction mined again after a reorg may have left its old event too
    ids = repo |> Events.secret_ids(contracts, owner) |> Enum.uniq()
    events = Events.of_secrets(repo, contracts, ids)

    ids
    |> Enum.map(&Secret.project(events[&1]))
    # The contract hashes the owner into the id and refuses a duplicate id, so
    # this drops nothing but a reorg leftover: a check, not a rule
    |> Enum.filter(&(&1.owner == owner))
  end

  # Hex is indexed in lowercase
  defp normalize(value), do: value |> String.downcase() |> without_nul()

  # Postgres refuses a NUL in a text parameter; no indexed value has one
  defp without_nul(value), do: String.replace(value, <<0>>, "�")
end
