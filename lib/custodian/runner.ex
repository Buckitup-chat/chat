defmodule Custodian.Runner do
  @moduledoc """
  Keeps an endorsed node running in the chat VM.

  `Chat.Recovery.Connectivity` starts it while the device is online and an
  endorsement is in force: from boot on a server, with the internet on a device.

  A node whose tree has died, or did not start, is started again with
  exponential backoff. The backoff starts over only once a node has stayed up for
  `max_backoff`, so one that starts and soon dies is not restarted at full speed.
  Waiting for Postgres is not the runner's work: `Custodian.Api` does it.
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

  @doc """
  The node as a service of the connectivity switch, which starts and stops it:
  an entry of `Chat.Recovery.Connectivity.Supervisor`'s `services:`.
  """
  def service, do: {:node, fn -> {__MODULE__, []} end, &Endorsement.in_force?/0}

  @doc """
  Starts the node if it may run now, asynchronously. One endorsed offline
  starts once online.
  """
  def reconcile, do: Connectivity.reconcile()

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
      {:stayed_up, ^node} -> {:noreply, %{state | failures: 0}}
      {:EXIT, ^node, reason} -> %{state | node: nil} |> back_off(reason)
      _ -> {:noreply, state}
    end
  end

  defp start_node(state) do
    case safely(state.start_node) do
      {:ok, pid} ->
        # With the pid, as the node may die before the message comes
        Process.send_after(self(), {:stayed_up, pid}, state.max_backoff)
        {:noreply, %{state | node: pid}}

      {:error, reason} ->
        back_off(state, reason)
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
