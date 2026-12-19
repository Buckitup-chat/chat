defmodule Chat.Recovery.Gateway.Tunnels do
  @moduledoc """
  The gateway's registry of tunnels: node id to the socket process that
  registered it (`pq_recovery_node_gateway` § Registration, § Limits).

  One socket per node id: a newer claim for the same id gets `:tunnel_replaced`
  sent to the older socket, which closes. Claims are serialized here, so the
  limits hold. A socket that dies leaves the table.

  Each tunnel counts against a bucket: `{:operator, operator}` when the
  gateway proved the operator, `{:unproven, :all}` otherwise. The limits are
  checked in order: tunnels in all, then the shared cap of unproven nodes,
  then tunnels per proven operator. An unproven node naming an operator takes
  none of that operator's slots.

  Lookups read a protected ETS table without a call.
  """

  use GenServer

  @table __MODULE__

  @defaults [max_per_operator: 5, max_total: 1_000, max_unproven: 100]

  @type bucket :: {:operator, String.t()} | {:unproven, :all}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Maps `node_id` to the calling process, counted against `bucket`, on registration"
  @spec claim(String.t(), bucket()) :: :ok | {:error, :limit}
  def claim(node_id, bucket), do: GenServer.call(__MODULE__, {:claim, node_id, bucket, self()})

  @doc """
  Moves `node_id`'s tunnel to `bucket` when its node sends a newer descriptor.
  `{:error, :replaced}` when the id is no longer the calling process's.
  """
  @spec reclaim(String.t(), bucket()) :: :ok | {:error, :limit | :replaced}
  def reclaim(node_id, bucket),
    do: GenServer.call(__MODULE__, {:reclaim, node_id, bucket, self()})

  @doc "The socket process of `node_id`, if it has a tunnel"
  @spec lookup(String.t()) :: pid() | nil
  def lookup(node_id) do
    case :ets.lookup(@table, node_id) do
      [{^node_id, pid, _bucket}] -> pid
      [] -> nil
    end
  end

  @impl true
  def init(opts) do
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])

    {:ok, @defaults |> Keyword.merge(opts) |> Map.new() |> Map.put(:monitors, %{})}
  end

  @impl true
  def handle_call(request, _from, state) do
    case request do
      {:claim, node_id, bucket, pid} -> take_slot(state, node_id, bucket, pid)
      {:reclaim, node_id, bucket, pid} -> move_slot(state, node_id, bucket, pid)
    end
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    :ets.match_delete(@table, {:_, pid, :_})

    {:noreply, %{state | monitors: Map.delete(state.monitors, pid)}}
  end

  defp take_slot(state, node_id, bucket, pid) do
    case check_limits(node_id, bucket, state) do
      :ok -> {:reply, :ok, register(state, node_id, bucket, pid)}
      error -> {:reply, error, state}
    end
  end

  defp move_slot(state, node_id, bucket, pid) do
    with {:own, true} <- {:own, lookup(node_id) == pid},
         :ok <- check_limits(node_id, bucket, state) do
      :ets.insert(@table, {node_id, pid, bucket})
      {:reply, :ok, state}
    else
      {:own, false} -> {:reply, {:error, :replaced}, state}
      error -> {:reply, error, state}
    end
  end

  # The node's own entry, if any, is not counted: it is replaced
  defp check_limits(node_id, bucket, state) do
    others = :ets.select(@table, [{{:"$1", :_, :"$2"}, [{:"=/=", :"$1", node_id}], [:"$2"]}])

    cond do
      length(others) >= state.max_total -> {:error, :limit}
      over_unproven?(bucket, others, state) -> {:error, :limit}
      over_operator?(bucket, others, state) -> {:error, :limit}
      true -> :ok
    end
  end

  defp over_unproven?({:unproven, _}, others, state),
    do: Enum.count(others, &match?({:unproven, _}, &1)) >= state.max_unproven

  defp over_unproven?(_bucket, _others, _state), do: false

  defp over_operator?({:operator, _} = bucket, others, state),
    do: Enum.count(others, &(&1 == bucket)) >= state.max_per_operator

  defp over_operator?(_bucket, _others, _state), do: false

  defp register(state, node_id, bucket, pid) do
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

    :ets.insert(@table, {node_id, pid, bucket})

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
