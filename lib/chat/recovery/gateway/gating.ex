defmodule Chat.Recovery.Gateway.Gating do
  @moduledoc """
  Whose nodes a `vouched` gateway carries (`pq_recovery_node_gateway` §
  Gating): an operator holding a vouch chain from the gateway's owner for
  `device.<device_id>.recovery.gateway`.

  Registration asks `vouched?/1`. This process re-asks it for every open
  tunnel's operator whenever a vouch token row changes, and closes the tunnels
  of operators no longer vouched for. A database trigger (`NOTIFY
  vouch_token_changed`) tells it of every change, synced ones included;
  changes that come close together are checked once.

  Runs under the gateway while its policy is `vouched`.
  """

  use GenServer

  alias Chat.Data.VouchToken
  alias Chat.DeviceId
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Pq.WriteGate
  alias Chat.Recovery.Gateway.Tunnels

  @channel "vouch_token_changed"
  @default_debounce 200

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
    # `:eventually` while reconnecting: the listen is replayed once connected
    {_ok_or_eventually, _ref} = Postgrex.Notifications.listen(conn, @channel)

    {:ok, %{debounce: Keyword.get(opts, :debounce, @default_debounce), scheduled: false}}
  end

  @impl true
  def handle_call(:recheck, _from, state) do
    close_unvouched()

    {:reply, :ok, state}
  end

  @impl true
  def handle_info(message, state) do
    case message do
      {:notification, _conn, _ref, @channel, _payload} when not state.scheduled ->
        Process.send_after(self(), :recheck, state.debounce)
        {:noreply, %{state | scheduled: true}}

      :recheck ->
        close_unvouched()
        {:noreply, %{state | scheduled: false}}

      _ ->
        {:noreply, state}
    end
  end

  defp close_unvouched do
    Tunnels.operator_tunnels()
    |> Enum.group_by(fn {operator, _pid} -> operator end, fn {_operator, pid} -> pid end)
    |> Enum.reject(fn {operator, _pids} -> vouched?(operator) end)
    |> Enum.flat_map(fn {_operator, pids} -> pids end)
    |> Enum.each(&send(&1, {:refuse, :not_vouched}))
  end

  defp listen_opts do
    Chat.Repo.config()
    |> Keyword.take([:hostname, :port, :database, :username, :password, :socket_dir])
    |> Keyword.put(:auto_reconnect, true)
  end
end
