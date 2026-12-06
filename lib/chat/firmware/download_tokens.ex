defmodule Chat.Firmware.DownloadTokens do
  @moduledoc """
  Single-use, short-lived tokens for decrypted firmware files, and the
  one-decrypt-at-a-time lock of `Chat.Firmware.Download`.

  Tokens live in a public ETS table as `{token, %{path, filename, expires_at}}`.
  `take/1` removes a token on first use. Expired entries and their files are swept
  every minute. The lock belongs to a process and is released when it exits.
  """

  use GenServer

  @table __MODULE__
  @ttl_ms :timer.minutes(10)
  @sweep_ms :timer.minutes(1)

  @type entry :: %{path: Path.t(), filename: String.t(), expires_at: integer()}

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec put(Path.t(), String.t(), non_neg_integer()) :: String.t()
  def put(path, filename, ttl_ms \\ @ttl_ms) do
    token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    :ets.insert(@table, {token, %{path: path, filename: filename, expires_at: now() + ttl_ms}})
    token
  end

  @doc "Atomic single use: the token is gone after the first call, valid or not."
  @spec take(String.t()) :: {:ok, entry()} | :error
  def take(token) do
    now = now()

    case :ets.take(@table, token) do
      [{_, %{expires_at: expires_at} = entry}] when expires_at > now -> {:ok, entry}
      [{_, entry}] -> discard(entry)
      [] -> :error
    end
  end

  @doc "Revokes a token and removes its file (the admin left without downloading). `nil` is a no-op."
  @spec drop(String.t() | nil) :: :ok
  def drop(token) do
    @table
    |> :ets.take(token)
    |> Enum.each(fn {_, entry} -> discard(entry) end)
  end

  @spec sweep_expired() :: :ok
  def sweep_expired do
    now = now()

    @table
    |> :ets.tab2list()
    |> Enum.filter(fn {_, %{expires_at: expires_at}} -> expires_at <= now end)
    |> Enum.each(fn {token, entry} ->
      :ets.delete(@table, token)
      discard(entry)
    end)
  end

  @spec acquire() :: :ok | {:error, :busy}
  def acquire, do: GenServer.call(__MODULE__, {:acquire, self()})

  @spec release() :: :ok
  def release, do: GenServer.call(__MODULE__, {:release, self()})

  defp discard(%{path: path}) do
    File.rm(path)
    :error
  end

  defp now, do: System.monotonic_time(:millisecond)

  @impl GenServer
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set])
    schedule_sweep()
    {:ok, %{owner: nil}}
  end

  @impl GenServer
  def handle_call(request, _from, state) do
    case {request, state.owner} do
      {{:acquire, pid}, nil} ->
        {:reply, :ok, %{state | owner: {pid, Process.monitor(pid)}}}

      {{:acquire, _}, _} ->
        {:reply, {:error, :busy}, state}

      {{:release, pid}, {pid, ref}} ->
        Process.demonitor(ref, [:flush])
        {:reply, :ok, %{state | owner: nil}}

      {{:release, _}, _} ->
        {:reply, :ok, state}
    end
  end

  @impl GenServer
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{owner: {_, ref}} = state),
    do: {:noreply, %{state | owner: nil}}

  def handle_info(:sweep, state) do
    sweep_expired()
    schedule_sweep()
    {:noreply, state}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, @sweep_ms)
end
