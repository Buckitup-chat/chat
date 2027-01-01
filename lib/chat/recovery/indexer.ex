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
  alias Chat.Recovery.Indexer.CaughtUp
  alias Chat.Recovery.Indexer.Reader
  alias Chat.Recovery.Indexer.Store

  @last_pass {__MODULE__, :last_pass}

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

  `last_pass_age` is how many seconds ago a pass last succeeded, whether or not
  there was a block to index, and `nil` before the first one since the process
  started. It is by the monotonic clock, which no client can move.
  """
  @spec status() :: %{
          indexing: boolean(),
          indexed_block: non_neg_integer() | nil,
          head_block: non_neg_integer() | nil,
          last_pass_age: non_neg_integer() | nil
        }
  def status do
    # Not asked of the process: an RPC call may keep it busy for seconds
    process = %{indexing: Process.whereis(__MODULE__) != nil, last_pass_age: last_pass_age()}

    # The database may be down or starting: the health endpoint must still answer
    with %{} = deployment <- deployment(),
         %{indexed_block: indexed, head_block: head} <-
           safely(fn -> Store.cursor(repo(), deployment) end) do
      process |> Map.merge(%{indexed_block: indexed, head_block: head})
    else
      nil -> process |> Map.merge(%{indexed_block: nil, head_block: nil})
      {:error, _} -> process |> Map.merge(%{indexed_block: nil, head_block: nil})
    end
  end

  defp last_pass_age do
    case :persistent_term.get(@last_pass, nil) do
      nil -> nil
      at -> System.monotonic_time(:second) - at
    end
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    opts = Keyword.merge(@defaults, opts)
    :persistent_term.erase(@last_pass)
    CaughtUp.forget()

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
      chain_checked?: false,
      range: Reader.max_range(),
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

    fn ->
      with :ok <- check_chain(state) do
        Reader.pass(repo, state.source, state.rewound != repo, state.range)
      end
    end
    |> safely()
    |> case do
      {:ok, :waiting} ->
        %{passed(state) | range: Reader.max_range()} |> schedule(state.poll_every)

      {:ok, :idle} ->
        state = passed(state)
        CaughtUp.mark(repo)
        %{state | range: Reader.max_range()} |> schedule(state.poll_every)

      {:ok, :caught_up} ->
        state = passed(state)
        CaughtUp.mark(repo)
        %{state | range: Reader.max_range(), rewound: repo} |> schedule(state.poll_every)

      # A range cut by a failure stays cut while catching up, so a provider's limit
      # is not hit on every other pass, and is full again once caught up
      {:ok, :behind} ->
        state = passed(state)
        # A round may look live until the blocks left are read
        CaughtUp.forget()
        %{state | rewound: repo} |> schedule(0)

      {:error, reason} ->
        state |> back_off(reason)
    end
  end

  defp check_chain(%{chain_checked?: true}), do: :ok
  defp check_chain(state), do: Reader.check_chain(state.source)

  defp passed(state) do
    :persistent_term.put(@last_pass, System.monotonic_time(:second))
    %{state | failures: 0, chain_checked?: true}
  end

  defp back_off(%{failures: failures} = state, reason) do
    delay = min(state.poll_every * 2 ** min(failures, 10), state.max_backoff)

    ["pass failed, next in ", inspect(delay), " ms: ", inspect(reason)] |> log(:warning)

    # A range the provider refuses, or too many blocks to ask the time of,
    # would fail the same way again: halving it guarantees progress
    %{state | failures: failures + 1, range: max(div(state.range, 2), 1)} |> schedule(delay)
  end

  defp schedule(state, delay) do
    Process.send_after(self(), :pass, delay)
    {:noreply, state}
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

  # The database may be down, starting or not migrated yet. Crashing on it would
  # use up the restarts and leave the indexer down until the next reconnect.
  defp safely(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  catch
    :exit, reason -> {:error, reason}
  end
end
