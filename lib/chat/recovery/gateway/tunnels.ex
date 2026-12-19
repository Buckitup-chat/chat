defmodule Chat.Recovery.Gateway.Tunnels do
  @moduledoc """
  The gateway's registry of tunnels: node id to the socket process that
  registered it (`pq_recovery_node_gateway` § Registration, § Limits).

  One socket per node id: a newer claim for the same id gets `:tunnel_replaced`
  sent to the older socket, which closes. Claims are serialized here, so the
  limits on tunnels per operator and in total hold. A socket that dies leaves
  the table.

  Lookups read a protected ETS table without a call.
  """

  use GenServer

  @table __MODULE__

  @defaults [max_per_operator: 5, max_total: 1_000]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Maps `node_id` to the calling process, counted against `operator`. Called by
  the socket again when its node sends a new descriptor.
  """
  @spec claim(String.t(), String.t()) :: :ok | {:error, :limit}
  def claim(node_id, operator),
    do: GenServer.call(__MODULE__, {:claim, node_id, operator, self()})

  @doc "The socket process of `node_id`, if it has a tunnel"
  @spec lookup(String.t()) :: pid() | nil
  def lookup(node_id) do
    case :ets.lookup(@table, node_id) do
      [{^node_id, pid, _operator}] -> pid
      [] -> nil
    end
  end

  @impl true
  def init(opts) do
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])

    {:ok, @defaults |> Keyword.merge(opts) |> Map.new() |> Map.put(:monitors, %{})}
  end

  @impl true
  def handle_call({:claim, node_id, operator, pid}, _from, state) do
    others = :ets.select(@table, [{{:"$1", :_, :"$2"}, [{:"=/=", :"$1", node_id}], [:"$2"]}])

    cond do
      length(others) >= state.max_total ->
        {:reply, {:error, :limit}, state}

      Enum.count(others, &(&1 == operator)) >= state.max_per_operator ->
        {:reply, {:error, :limit}, state}

      true ->
        {:reply, :ok, register(state, node_id, operator, pid)}
    end
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    :ets.match_delete(@table, {:_, pid, :_})

    {:noreply, %{state | monitors: Map.delete(state.monitors, pid)}}
  end

  defp register(state, node_id, operator, pid) do
    state =
      case lookup(node_id) do
        nil ->
          state

        ^pid ->
          state

        older ->
          send(older, :tunnel_replaced)
          forget(state, older)
      end

    :ets.insert(@table, {node_id, pid, operator})

    %{state | monitors: Map.put_new_lazy(state.monitors, pid, fn -> Process.monitor(pid) end)}
  end

  # Every registered socket is monitored
  defp forget(state, pid) do
    {ref, monitors} = Map.pop!(state.monitors, pid)
    Process.demonitor(ref, [:flush])
    :ets.match_delete(@table, {:_, pid, :_})

    %{state | monitors: monitors}
  end
end
