defmodule Chat.Recovery.Gateway.Gating do
  @moduledoc """
  Whose nodes a `vouched` gateway carries (`pq_recovery_node_gateway` §
  Gating): an operator holding a vouch chain from the gateway's owner for
  `device.<device_id>.recovery.gateway`.

  Registration asks `vouched?/1`. This process re-asks it for every open
  tunnel's operator and closes the tunnels of operators no longer vouched for:

  - whenever a vouch token row changes. A database trigger (`NOTIFY
    vouch_token_changed`) tells it of every change, synced ones included;
    changes that come close together are checked once;
  - when it starts and every 5 min: a change made while nobody listened, here
    restarting or the connection down, is not notified again.

  A re-check the database fails keeps the tunnels and is retried in 5 s.

  Runs under the gateway while its policy is `vouched`.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Data.VouchToken
  alias Chat.DeviceId
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Pq.WriteGate
  alias Chat.Recovery.Gateway.Tunnels

  @channel "vouch_token_changed"
  @defaults [
    debounce: 200,
    recheck_every: :timer.minutes(5),
    retry_after: :timer.seconds(5)
  ]

  @doc "The resource a gateway's owner vouches for"
  @spec scope() :: String.t()
  def scope, do: "device.#{DeviceId.id()}.recovery.gateway"

  @doc """
  Whether `operator` may use this gateway: it is the gateway's owner, or holds
  a vouch chain from the owner for `scope/0`. Nobody is, before the gateway
  has an owner.
  """
  @spec vouched?(String.t()) :: boolean()
  def vouched?(operator) do
    case OwnerBootstrap.owner() do
      nil -> false
      %{user_hash: ^operator} -> true
      %{user_hash: owner} -> chained?(owner, operator)
    end
  end

  defp chained?(owner, operator),
    do:
      match?({:ok, _}, VouchToken.chain_distance(owner, operator, scope(), WriteGate.max_depth()))

  @doc "Re-checks every open tunnel's operator now, closing those no longer vouched for"
  @spec recheck() :: :ok
  def recheck, do: GenServer.call(__MODULE__, :recheck)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    {:ok, conn} = Postgrex.Notifications.start_link(listen_opts())
    # `:eventually` while not connected: the listen is replayed once connected
    {_ok_or_eventually, _ref} = Postgrex.Notifications.listen(conn, @channel)

    state = @defaults |> Keyword.merge(opts) |> Map.new() |> Map.put(:scheduled, false)
    schedule_periodic(state)

    {:ok, state, {:continue, :recheck}}
  end

  @impl true
  def handle_continue(:recheck, state), do: {:noreply, recheck_or_retry(state)}

  @impl true
  def handle_call(:recheck, _from, state) do
    {:reply, :ok, recheck_or_retry(state)}
  end

  @impl true
  def handle_info(message, state) do
    case message do
      {:notification, _conn, _ref, @channel, _payload} when not state.scheduled ->
        {:noreply, schedule(state, state.debounce)}

      :recheck ->
        {:noreply, recheck_or_retry(%{state | scheduled: false})}

      # Apart from `:recheck`: a notification must not start a cycle of its own
      :periodic_recheck ->
        schedule_periodic(state)
        {:noreply, recheck_or_retry(state)}

      _ ->
        {:noreply, state}
    end
  end

  defp recheck_or_retry(state) do
    case close_unvouched() do
      :ok -> state
      :failed when state.scheduled -> state
      :failed -> schedule(state, state.retry_after)
    end
  end

  defp schedule(state, delay) do
    Process.send_after(self(), :recheck, delay)

    %{state | scheduled: true}
  end

  defp schedule_periodic(state),
    do: Process.send_after(self(), :periodic_recheck, state.recheck_every)

  # A database failure says nothing about a vouch: every tunnel stays
  defp close_unvouched do
    Tunnels.operator_tunnels()
    |> Enum.group_by(fn {operator, _pid} -> operator end, fn {_operator, pid} -> pid end)
    |> Enum.reject(fn {operator, _pids} -> vouched?(operator) end)
    |> Enum.flat_map(fn {_operator, pids} -> pids end)
    |> Enum.each(&send(&1, {:refuse, :not_vouched}))
  rescue
    error -> recheck_failed(inspect(error.__struct__))
  catch
    :exit, reason -> recheck_failed(inspect(reason))
  end

  defp recheck_failed(reason) do
    ["re-check failed: ", reason] |> log(:warning)

    :failed
  end

  defp listen_opts do
    Chat.Repo.config()
    |> Keyword.take([:hostname, :port, :database, :username, :password, :socket_dir])
    |> Keyword.merge(auto_reconnect: true, sync_connect: false)
  end
end
