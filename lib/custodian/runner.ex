defmodule Custodian.Runner do
  @moduledoc """
  Keeps an endorsed node running in the chat VM.

  `Chat.Recovery.Connectivity` starts it while the device is online and an
  endorsement is in force: from boot on a server, with the internet on a device.

  `Custodian.Supervisor` cannot start while Postgres is down, starting or not
  migrated yet. The runner tries again with exponential backoff, also when the
  node's tree has died.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Connectivity
  alias Custodian.Endorsement

  @defaults [
    retry_after: :timer.seconds(1),
    max_backoff: :timer.minutes(1),
    start_node: &Custodian.Supervisor.start_link/0
  ]

  @doc "Hands the node to the connectivity switch, which starts and stops it"
  def register(switch \\ Connectivity),
    do: Connectivity.register(:node, fn -> {__MODULE__, []} end, &Endorsement.in_force?/0, switch)

  @doc "Starts the node if it may run now. One endorsed offline starts once online."
  def reconcile do
    Connectivity.reconcile()
  catch
    # The switch is down or busy: it reconciles by itself when it is back
    :exit, reason -> ["node not started yet: ", inspect(reason)] |> log(:warning)
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    # For `terminate/2`, and to outlive the node's tree
    Process.flag(:trap_exit, true)

    state =
      @defaults
      |> Keyword.merge(opts)
      |> Map.new()
      |> Map.merge(%{node: nil, failures: 0})

    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, state), do: start_node(state)

  @impl true
  def handle_info(message, %{node: node} = state) do
    case message do
      :start -> start_node(state)
      {:EXIT, ^node, reason} -> %{state | node: nil} |> back_off(reason)
      _ -> {:noreply, state}
    end
  end

  defp start_node(state) do
    case safely(state.start_node) do
      {:ok, pid} -> {:noreply, %{state | node: pid, failures: 0}}
      {:error, reason} -> back_off(state, reason)
    end
  end

  defp safely(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  catch
    :exit, reason -> {:error, reason}
  end

  defp back_off(%{failures: failures} = state, reason) do
    delay = min(state.retry_after * 2 ** min(failures, 10), state.max_backoff)

    ["node is not running, next start in ", inspect(delay), " ms: ", inspect(reason)]
    |> log(:warning)

    Process.send_after(self(), :start, delay)
    {:noreply, %{state | failures: failures + 1}}
  end

  # The node is down before the runner is, so a new runner finds its name free
  @impl true
  def terminate(_reason, %{node: node}) do
    if node, do: Supervisor.stop(node, :shutdown)
  catch
    :exit, _ -> :ok
  end
end
