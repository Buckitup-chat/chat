defmodule Chat.TimeKeeper do
  @moduledoc """
  Maintains accurate time on devices without a battery-backed RTC.

  On boot, tries NTP briefly, then falls back to a persisted time file,
  then to file mtime heuristics. Sets system clock ONCE at boot.

  After boot, tracks time as a monotonic offset. LiveView clients call
  `update_time/1` to refine the offset without touching the system clock
  (avoiding Postgrex pool disruption). Once real time is known, they can't
  push the clock ahead of it (see `Chat.TimeKeeper.RealTime`). On a device
  `Chat.TimeKeeper.NetworkTime` asks the network while there is internet.

  All non-Ecto code should use `now/0` or `now_unix/0` instead of
  `DateTime.utc_now()`.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Db
  alias Chat.TimeKeeper.RealTime
  alias Chat.TimeKeeper.Source
  alias Chat.TimeKeeper.SystemClock

  @persist_interval :timer.minutes(3)
  @pt_key {__MODULE__, :offset}
  @chain_key {__MODULE__, :chain_time_taken}

  # --- Public API (lock-free reads via :persistent_term) ---

  @doc "Current time as DateTime. Replaces `DateTime.utc_now()`."
  def now do
    now_unix()
    |> DateTime.from_unix!()
  end

  @doc "Current time as unix seconds."
  def now_unix do
    case :persistent_term.get(@pt_key, nil) do
      nil -> DateTime.utc_now() |> DateTime.to_unix()
      offset -> System.monotonic_time(:second) + offset
    end
  end

  @doc "Current global monotonic offset."
  def monotonic_offset do
    :persistent_term.get(@pt_key, nil) ||
      monotonic_offset(DateTime.utc_now() |> DateTime.to_unix())
  end

  @doc "Compute monotonic offset from a unix timestamp."
  def monotonic_offset(unix_timestamp) do
    unix_timestamp - System.monotonic_time(:second)
  end

  @doc "Convert a monotonic offset back to unix seconds."
  def monotonic_to_unix(offset) do
    System.monotonic_time(:second) + offset
  end

  @doc """
  Accept a time update from a client. Updates offset only if newer, and not
  far ahead of real time where that is known (`RealTime.allows?/1`).
  """
  def update_time(unix_timestamp) when is_integer(unix_timestamp) do
    case GenServer.whereis(__MODULE__) do
      nil -> :ok
      _pid -> GenServer.cast(__MODULE__, {:update_time, unix_timestamp})
    end
  end

  @doc """
  Takes the time a network source answered; the clock only moves forward.

  - `:ntp` is real time: trusted as is, and from now on it limits the clients.
  - `:chain`, the time of the latest block, is a lower bound that may be long
    past. It never makes real time known, so clients can still correct the
    clock, and a block implausibly far ahead is ignored.
  """
  @spec network_time(:ntp | :chain, integer()) :: :ok
  def network_time(source, unix_timestamp)
      when source in [:ntp, :chain] and is_integer(unix_timestamp),
      do: GenServer.cast(__MODULE__, {:network_time, source, unix_timestamp})

  @doc """
  Whether the clock had a time from a network source since boot: NTP, or the
  chain. Always true on a server, whose OS keeps the clock.
  """
  @spec synced?() :: boolean()
  def synced?, do: RealTime.unix() != nil or :persistent_term.get(@chain_key, false)

  # --- Boot-time API (callable before GenServer starts) ---

  @doc """
  Set system time on first boot. Tries NTP, falls back to persisted time
  or DB file mtimes. Only advances the clock forward.

  An NTP time older than this build is wrong, for example from a router whose
  own clock is not set: it counts as no answer.

  Ensure that your vm.args allows for timewarps:

    `+C multi_time_warp`
  """
  def set_initial_system_time do
    built_at = RealTime.build_timestamp()

    built_at
    |> DateTime.from_unix!()
    |> SystemClock.advance()

    path = Source.persist_path()

    case Source.try_ntp() do
      {:ok, unix} when unix >= built_at ->
        log("NTP time acquired", :info)
        RealTime.put(unix)
        DateTime.from_unix!(unix)

      {:ok, unix} ->
        ["NTP time ignored, older than this build: ", Integer.to_string(unix)] |> log(:warning)
        best_known_time(path)

      :error ->
        best_known_time(path)
    end
    |> SystemClock.advance()
  end

  @doc "Accept a DateTime from a client and update the offset."
  def set_time(%NaiveDateTime{} = time) do
    time
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.to_unix()
    |> update_time()
  end

  def set_time(%DateTime{} = time) do
    time
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.to_unix()
    |> update_time()
  end

  @doc false
  def best_local_time do
    [db_time(), persist_file_time(), static_time()]
    |> Enum.reject(&is_nil/1)
    |> List.flatten()
    |> Enum.max()
    |> DateTime.from_unix!()
  end

  # --- GenServer ---

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    path = Source.persist_path()

    offset =
      (RealTime.unix() || System.os_time(:second))
      |> monotonic_offset()

    :persistent_term.put(@pt_key, offset)

    timer = Process.send_after(self(), :persist, @persist_interval)

    log("started, offset=#{offset}", :info)

    {:ok, %{offset: offset, persist_path: path, persist_timer: timer}}
  end

  @impl true
  def handle_cast(message, state) do
    state =
      case message do
        {:update_time, unix} ->
          if RealTime.allows?(unix), do: move_forward(state, unix), else: state

        {:network_time, :ntp, unix} ->
          state |> move_forward(unix) |> tap(fn _ -> RealTime.put(unix) end)

        {:network_time, :chain, unix} ->
          take_block_time(state, unix)
      end

    {:noreply, state}
  end

  @impl true
  def handle_info(:persist, state) do
    unix = System.monotonic_time(:second) + state.offset

    persist_time(unix, state.persist_path)

    timer = Process.send_after(self(), :persist, @persist_interval)
    {:noreply, %{state | persist_timer: timer}}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # --- Private ---

  defp move_forward(state, unix_timestamp) do
    current_unix = monotonic_to_unix(state.offset)

    if unix_timestamp > current_unix do
      new_offset = monotonic_offset(unix_timestamp)
      :persistent_term.put(@pt_key, new_offset)

      persist_time(unix_timestamp, state.persist_path)

      ["offset updated, delta=", Integer.to_string(unix_timestamp - current_unix), "s"]
      |> log(:debug)

      %{state | offset: new_offset}
    else
      state
    end
  end

  defp take_block_time(state, unix_timestamp) do
    if RealTime.plausible_block?(unix_timestamp, monotonic_to_unix(state.offset)) do
      state
      |> move_forward(unix_timestamp)
      |> tap(fn _ -> :persistent_term.put(@chain_key, true) end)
    else
      ["block time ignored, too far ahead: ", Integer.to_string(unix_timestamp)] |> log(:warning)
      state
    end
  end

  defp persist_time(unix, path) do
    case File.write(path, Integer.to_string(unix)) do
      :ok -> :ok
      {:error, reason} -> log("persist failed: #{inspect(reason)}", :warning)
    end
  end

  defp best_known_time(path) do
    persisted = Source.read_persisted_time(path)
    decided = best_local_time()

    if persisted && DateTime.to_unix(persisted) <= RealTime.unverified_limit(),
      do: Enum.max([persisted, decided], DateTime),
      else: decided
  end

  defp persist_file_time do
    Source.persist_path()
    |> path_time()
  end

  defp db_time do
    "#{Db.file_path()}/*.cub"
    |> path_time()
  end

  defp static_time, do: [RealTime.build_timestamp()]

  defp path_time(wildcard) do
    wildcard
    |> Path.wildcard()
    |> Enum.map(fn file ->
      %{atime: atime, mtime: mtime, ctime: ctime} = file |> File.lstat!(time: :posix)

      [atime, mtime, ctime]
      |> Enum.max()
    end)
    |> then(fn
      [] -> nil
      x -> x
    end)
  end
end
