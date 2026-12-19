defmodule Chat.Recovery.Gateway.RateLimiter do
  @moduledoc """
  Forwarded requests per minute, per node and per client address
  (`pq_recovery_node_gateway` § Limits): a sliding window over in-memory
  counters, kept as `Chat.Turn.RateLimiter` keeps them. A restart resets them:
  they are abuse limits, not accounting.

  A request is counted against both keys only when neither is over its limit.
  """

  use GenServer

  alias Chat.Recovery.Gateway.Tunnels

  @table __MODULE__
  @window :timer.minutes(1)
  @sweep_interval :timer.minutes(5)

  @defaults [max_requests_per_node: 60, max_requests_per_address: 30]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Counts a request for `node_id` from the client `address`, or answers how
  many seconds until one of them is under its limit again
  """
  @spec check_and_increment(String.t(), Tunnels.address()) ::
          :ok | {:error, :rate_limited, pos_integer()}
  def check_and_increment(node_id, address) do
    now = now()
    [{:limits, limits}] = :ets.lookup(@table, :limits)

    keys = [
      {{:node, node_id}, limits.max_requests_per_node},
      {{:address, address}, limits.max_requests_per_address}
    ]

    case Enum.find_value(keys, &retry_after(&1, now)) do
      nil ->
        Enum.each(keys, fn {key, _limit} -> :ets.insert(@table, {key, now}) end)

      seconds ->
        {:error, :rate_limited, seconds}
    end
  end

  @impl true
  def init(opts) do
    :ets.new(@table, [:named_table, :duplicate_bag, :public, write_concurrency: true])
    :ets.insert(@table, {:limits, @defaults |> Keyword.merge(opts) |> Map.new()})
    schedule_sweep()

    {:ok, %{}}
  end

  @impl true
  def handle_info(:sweep, state) do
    cutoff = now() - @window

    :ets.select_delete(@table, [
      {{:_, :"$1"}, [{:is_integer, :"$1"}, {:"=<", :"$1", cutoff}], [true]}
    ])

    schedule_sweep()

    {:noreply, state}
  end

  defp retry_after({key, limit}, now) do
    times = :ets.select(@table, [{{key, :"$1"}, [{:>, :"$1", now - @window}], [:"$1"]}])

    if length(times) >= limit,
      do: max(div(Enum.min(times) + @window - now + 999, 1000), 1)
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, @sweep_interval)

  defp now, do: System.monotonic_time(:millisecond)
end
