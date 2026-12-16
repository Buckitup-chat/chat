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
  contract addresses.
  """

  alias Chat.Db
  alias Chat.Recovery.Config
  alias Chat.Recovery.Eth.Abi
  alias Chat.Recovery.Eth.Rpc
  alias Chat.Recovery.Indexer
  alias Chat.Recovery.ReadApi.Events
  alias Chat.Recovery.ReadApi.Secret
  alias Chat.Recovery.ReadApi.View
  alias Chat.TimeKeeper

  @max_events 500
  @default_events 100

  @type error :: {:error, :not_configured | :not_found | :unreachable | :bad_answer}

  @doc "The secrets `owner` added, the newest first"
  @spec secrets(String.t()) :: {:ok, [map()]} | error()
  def secrets(owner) do
    with {:ok, contracts} <- contracts() do
      repo = Db.repo()
      ids = Events.secret_ids(repo, contracts, normalize(owner))
      events = Events.of_secrets(repo, contracts, ids)
      now = TimeKeeper.now_unix()

      ids
      |> Enum.map(&(events[&1] |> Secret.project() |> View.secret(contracts.chain_id, now)))
      |> then(&{:ok, &1})
    end
  end

  @spec secret(String.t()) :: {:ok, map()} | error()
  def secret(id) do
    with {:ok, contracts} <- contracts(),
         {:ok, secret} <- find(contracts, id),
         do: {:ok, View.secret(secret, contracts.chain_id, TimeKeeper.now_unix())}
  end

  @doc "Share records of every version of a secret, none for an unknown one"
  @spec guardians(String.t()) :: {:ok, [map()]} | error()
  def guardians(id) do
    with {:ok, contracts} <- contracts() do
      contracts
      |> events_of(id)
      |> Enum.flat_map(&if(&1.name == "GuardianShareSet", do: [View.guardian(&1)], else: []))
      |> Enum.sort_by(&{&1.version, &1.stealthAddress})
      |> then(&{:ok, &1})
    end
  end

  @spec round_state(String.t()) :: {:ok, map()} | error()
  def round_state(id) do
    with {:ok, contracts} <- contracts(),
         {:ok, secret} <- find(contracts, id),
         do: {:ok, %{roundState: View.round_state(secret, TimeKeeper.now_unix())}}
  end

  @doc """
  Whether `account` may decrypt as far as the index knows. What releases a
  share must ask the contract: a round closed since is not seen here.
  """
  @spec can_decrypt(String.t(), String.t()) :: {:ok, map()} | error()
  def can_decrypt(id, account) do
    with {:ok, contracts} <- contracts(),
         {:ok, secret} <- find(contracts, id) do
      allowed? = Secret.can_decrypt?(secret, normalize(account), TimeKeeper.now_unix())
      {:ok, %{canDecrypt: allowed?}}
    else
      {:error, :not_found} -> {:ok, %{canDecrypt: false}}
      {:error, :not_configured} = error -> error
    end
  end

  @doc """
  The encrypted share of the secret's current version, from the contract:
  `:unreachable` while the RPC is, `:bad_answer` when it answers nonsense.
  """
  @spec share(String.t(), String.t(), keyword()) :: {:ok, map()} | error()
  def share(id, stealth_address, rpc_opts \\ []) do
    with {:ok, contracts} <- contracts(),
         "" <> url <- Config.rpc_url() || {:error, :not_configured},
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
      {:error, {:rpc, code, message}} -> {:error, refusal(code, message)}
      {:error, :malformed} -> {:error, :bad_answer}
      {:error, _} = error -> error
    end
  end

  # `getShare` reverts for an unknown secret only. Any other error is the node's own
  defp refusal(code, message) do
    if code == 3 or (is_binary(message) and message =~ ~r/revert/i),
      do: :not_found,
      else: :unreachable
  end

  @spec meta_address(String.t(), String.t()) :: {:ok, map()} | error()
  def meta_address(wallet, scheme) do
    with {:ok, contracts} <- contracts() do
      case Events.meta_address(Db.repo(), contracts, normalize(wallet), normalize(scheme)) do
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

    with {:ok, contracts} <- contracts() do
      Db.repo()
      |> Events.latest(contracts, id, name, limit)
      |> View.events()
      |> then(&{:ok, &1})
    end
  end

  @doc """
  Always answers, also without a database. `ok` means that the index is there
  and kept up. The blocks are the stored ones; the dispatcher is the relayer's,
  which this server does not run.
  """
  @spec health() :: map()
  def health do
    {db_ok?, index} = index_status()

    %{
      status: if(db_ok? and index.indexing, do: "ok", else: "degraded"),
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

  defp unknown_status,
    do: %{indexing: Process.whereis(Indexer) != nil, indexed_block: nil, head_block: nil}

  defp find(contracts, id) do
    case contracts |> events_of(id) |> Secret.project() do
      nil -> {:error, :not_found}
      secret -> {:ok, secret}
    end
  end

  defp events_of(contracts, id) do
    id = normalize(id)

    Db.repo()
    |> Events.of_secrets(contracts, [id])
    |> Map.get(id, [])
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

  # Hex is indexed in lowercase
  defp normalize(value), do: value |> String.downcase() |> without_nul()

  # Postgres refuses a NUL in a text parameter; no indexed value has one
  defp without_nul(value), do: String.replace(value, <<0>>, "�")
end
