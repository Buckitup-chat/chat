defmodule Chat.Recovery.Indexer do
  @moduledoc """
  Indexes the recovery contracts' events into this server's own Postgres
  (`pq_recovery_services` § Indexer and read API).

  Runs under `Chat.Recovery.Connectivity`: from boot on a server, while there
  is internet on a device. Every start goes `REORG_DEPTH` blocks back from the
  stored cursor and reads them again, and so does a switch of the Default
  storage unit, whose database has its own cursor.

  A failed pass, be it the RPC or the database, is retried with exponential
  backoff; the process stays up.

  It needs `CHAIN_ID` and `START_BLOCK` besides what `Config.enabled?/1` asks
  for. Without them it does not run: there is no safe guess for the block to
  start from.
  """

  use GenServer

  use Toolbox.OriginLog

  import Chat.Db, only: [repo: 0]

  alias Chat.Recovery.Config
  alias Chat.Recovery.Indexer.Reader
  alias Chat.Recovery.Indexer.Store

  @defaults [poll_every: :timer.seconds(10), max_backoff: :timer.minutes(5)]

  @doc """
  The indexer as a service of the connectivity switch, which starts and stops
  it: an entry of `Chat.Recovery.Connectivity.Supervisor`'s `services:`.
  """
  def service do
    if Config.enabled?(:indexer) and is_nil(deployment()),
      do: "not indexing: CHAIN_ID and START_BLOCK must be set" |> log(:error)

    {:indexer, fn -> {__MODULE__, []} end, &runnable?/0}
  end

  defp runnable?, do: Config.enabled?(:indexer) and deployment() != nil

  @doc """
  `indexing` says whether the process runs, also while it backs off. The blocks
  are the stored ones, `nil` before anything is stored.
  """
  @spec status() :: %{
          indexing: boolean(),
          indexed_block: non_neg_integer() | nil,
          head_block: non_neg_integer() | nil
        }
  def status do
    # Not asked of the process: an RPC call may keep it busy for seconds
    indexing? = Process.whereis(__MODULE__) != nil

    with %{} = deployment <- deployment(),
         %{indexed_block: indexed, head_block: head} <- Store.cursor(repo(), deployment) do
      %{indexing: indexing?, indexed_block: indexed, head_block: head}
    else
      nil -> %{indexing: indexing?, indexed_block: nil, head_block: nil}
    end
  end

  defp deployment do
    with chain_id when is_integer(chain_id) <- Config.chain_id(),
         start_block when is_integer(start_block) <- Config.start_block(),
         "" <> secret_recovery <- Config.secret_recovery_address(),
         "" <> key_registry <- Config.key_registry_address() do
      %{
        chain_id: chain_id,
        secret_recovery_address: String.downcase(secret_recovery),
        key_registry_address: String.downcase(key_registry),
        start_block: start_block
      }
    end
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    opts = Keyword.merge(@defaults, opts)

    state = %{
      source: %{
        deployment: deployment(),
        rpc_url: Config.rpc_url(),
        rpc_opts: Keyword.get(opts, :rpc_opts, []),
        reorg_depth: Config.reorg_depth()
      },
      poll_every: Keyword.fetch!(opts, :poll_every),
      max_backoff: Keyword.fetch!(opts, :max_backoff),
      rewound: nil,
      failures: 0
    }

    {:ok, state, {:continue, :pass}}
  end

  @impl true
  def handle_continue(:pass, state), do: pass(state)

  @impl true
  def handle_info(message, state) do
    case message do
      :pass -> pass(state)
      _ -> {:noreply, state}
    end
  end

  defp pass(state) do
    repo = repo()

    case safely(fn -> Reader.pass(repo, state.source, state.rewound != repo) end) do
      {:ok, :idle} -> %{state | failures: 0} |> schedule(state.poll_every)
      {:ok, :caught_up} -> %{state | failures: 0, rewound: repo} |> schedule(state.poll_every)
      {:ok, :behind} -> %{state | failures: 0, rewound: repo} |> schedule(0)
      {:error, reason} -> state |> back_off(reason)
    end
  end

  # The database may be down, starting or not migrated yet. Crashing on it would
  # use up the restarts and leave the indexer down until the next reconnect.
  defp safely(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  catch
    :exit, reason -> {:error, reason}
  end

  defp back_off(%{failures: failures} = state, reason) do
    delay = min(state.poll_every * 2 ** min(failures, 10), state.max_backoff)

    ["pass failed, next in ", inspect(delay), " ms: ", inspect(reason)] |> log(:warning)

    %{state | failures: failures + 1} |> schedule(delay)
  end

  defp schedule(state, delay) do
    Process.send_after(self(), :pass, delay)
    {:noreply, state}
  end
end
