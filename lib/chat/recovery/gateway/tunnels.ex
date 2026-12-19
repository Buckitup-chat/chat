defmodule Chat.Recovery.Gateway.Tunnels do
  @moduledoc """
  The gateway's registry of tunnels: node id to the socket process that
  registered it (`pq_recovery_node_gateway` § Registration, § Limits).

  One socket per node id: a newer claim for the same id gets `:tunnel_replaced`
  sent to the older socket, which closes. Claims are serialized here, so the
  limits hold. A socket that dies leaves the table.

  Each tunnel counts against a bucket: `{:operator, operator}` when the
  gateway proved the operator, `{:unproven, :all}` otherwise, and against the
  client address it came from (`Chat.Recovery.Gateway.address_key/1`). The
  limits are checked in order: tunnels in all, then tunnels per address
  (proven or not), then the shared cap of unproven nodes, then tunnels per
  proven operator. An unproven node naming an operator takes none of that
  operator's slots.

  A card proves which operator endorsed a node, not that the operator is one
  person, so the address limit is what bounds one party on an open gateway.

  Lookups read a protected ETS table without a call.
  """

  use GenServer

  @table __MODULE__

  @defaults [max_per_address: 10, max_per_operator: 5, max_total: 1_000, max_unproven: 100]

  @type bucket :: {:operator, String.t()} | {:unproven, :all}
  @type address :: :inet.ip4_address() | {:v6, char(), char(), char(), char()}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Maps `node_id` to the calling process on registration, counted against
  `bucket` and the client `address`
  """
  @spec claim(String.t(), bucket(), address()) :: :ok | {:error, :limit}
  def claim(node_id, bucket, address),
    do: GenServer.call(__MODULE__, {:claim, node_id, bucket, address, self()})

  @doc """
  Moves `node_id`'s tunnel to `bucket` when its node sends a newer descriptor.
  The address stays: same socket, same peer. `{:error, :replaced}` when the id
  is no longer the calling process's.
  """
  @spec reclaim(String.t(), bucket()) :: :ok | {:error, :limit | :replaced}
  def reclaim(node_id, bucket),
    do: GenServer.call(__MODULE__, {:reclaim, node_id, bucket, self()})

  @doc "The socket process of `node_id`, if it has a tunnel"
  @spec lookup(String.t()) :: pid() | nil
  def lookup(node_id) do
    case :ets.lookup(@table, node_id) do
      [{^node_id, pid, _bucket, _address}] -> pid
      [] -> nil
    end
  end

  @doc """
  `{operator, socket}` of every tunnel whose operator the gateway proved;
  none while the registry is down
  """
  @spec operator_tunnels() :: [{String.t(), pid()}]
  def operator_tunnels do
    case :ets.whereis(@table) do
      :undefined -> []
      table -> :ets.select(table, [{{:_, :"$1", {:operator, :"$2"}, :_}, [], [{{:"$2", :"$1"}}]}])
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
      {:claim, node_id, bucket, address, pid} -> take_slot(state, {node_id, bucket, address}, pid)
      {:reclaim, node_id, bucket, pid} -> move_slot(state, node_id, bucket, pid)
    end
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    :ets.match_delete(@table, {:_, pid, :_, :_})

    {:noreply, %{state | monitors: Map.delete(state.monitors, pid)}}
  end

  defp take_slot(state, {node_id, bucket, address} = slot, pid) do
    case check_limits(node_id, bucket, address, state) do
      :ok -> {:reply, :ok, register(state, slot, pid)}
      error -> {:reply, error, state}
    end
  end

  defp move_slot(state, node_id, bucket, pid) do
    with {:own, [{^node_id, ^pid, _bucket, address}]} <- {:own, :ets.lookup(@table, node_id)},
         :ok <- check_limits(node_id, bucket, address, state) do
      :ets.insert(@table, {node_id, pid, bucket, address})
      {:reply, :ok, state}
    else
      {:own, _} -> {:reply, {:error, :replaced}, state}
      error -> {:reply, error, state}
    end
  end

  # The node's own entry, if any, is not counted: it is replaced
  defp check_limits(node_id, bucket, address, state) do
    others =
      :ets.select(@table, [
        {{:"$1", :_, :"$2", :"$3"}, [{:"=/=", :"$1", node_id}], [{{:"$2", :"$3"}}]}
      ])

    cond do
      length(others) >= state.max_total -> {:error, :limit}
      over_address?(address, others, state) -> {:error, :limit}
      over_unproven?(bucket, others, state) -> {:error, :limit}
      over_operator?(bucket, others, state) -> {:error, :limit}
      true -> :ok
    end
  end

  defp over_address?(address, others, state),
    do: Enum.count(others, &match?({_bucket, ^address}, &1)) >= state.max_per_address

  defp over_unproven?({:unproven, _}, others, state),
    do: Enum.count(others, &match?({{:unproven, _}, _address}, &1)) >= state.max_unproven

  defp over_unproven?(_bucket, _others, _state), do: false

  defp over_operator?({:operator, _} = bucket, others, state),
    do: Enum.count(others, &match?({^bucket, _address}, &1)) >= state.max_per_operator

  defp over_operator?(_bucket, _others, _state), do: false

  defp register(state, {node_id, bucket, address}, pid) do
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

    :ets.insert(@table, {node_id, pid, bucket, address})

    %{state | monitors: Map.put_new_lazy(state.monitors, pid, fn -> Process.monitor(pid) end)}
  end

  # Every registered socket is monitored
  defp forget(state, pid) do
    {ref, monitors} = Map.pop!(state.monitors, pid)
    Process.demonitor(ref, [:flush])
    :ets.match_delete(@table, {:_, pid, :_, :_})

    %{state | monitors: monitors}
  end
end
