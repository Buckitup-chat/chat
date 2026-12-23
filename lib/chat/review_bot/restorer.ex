defmodule Chat.ReviewBot.Restorer do
  @moduledoc """
  Keeps the kept review bots running: `Runner.reconcile/0` right after start and
  then every tick. Permanent and placed after `WorkerSupervisor` under
  `:rest_for_one`, so a crash of the `Registry` or the `WorkerSupervisor` brings
  the bots back. A bot whose `origin_bots` row is not here yet, or that crashed,
  is tried again next tick. Logs when the repo is not ready and when counts change.
  """

  use GenServer
  use Toolbox.OriginLog

  alias Chat.ReviewBot.Runner

  @tick_ms :timer.seconds(10)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Runs a reconcile now, returns its counts (`:repo_not_ready` while the repo boots)."
  def reconcile_now(server \\ __MODULE__), do: GenServer.call(server, :reconcile, 30_000)

  @impl true
  def init(opts) do
    state = %{tick_ms: Keyword.get(opts, :tick_ms, @tick_ms), last: nil}
    {:ok, state, {:continue, :reconcile}}
  end

  @impl true
  def handle_continue(:reconcile, state) do
    state |> reconcile() |> schedule() |> then(&{:noreply, &1})
  end

  @impl true
  def handle_info(:tick, state) do
    state |> reconcile() |> schedule() |> then(&{:noreply, &1})
  end

  @impl true
  def handle_call(:reconcile, _from, state) do
    state = reconcile(state)
    {:reply, state.last, state}
  end

  defp reconcile(state) do
    counts = if Chat.Db.repo_ready?(), do: Runner.reconcile(), else: :repo_not_ready

    if counts != state.last, do: log("Review bots: #{inspect(counts)}", :info)

    %{state | last: counts}
  end

  defp schedule(state) do
    Process.send_after(self(), :tick, state.tick_ms)
    state
  end
end
