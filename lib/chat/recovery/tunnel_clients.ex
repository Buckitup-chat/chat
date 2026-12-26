defmodule Chat.Recovery.TunnelClients do
  @moduledoc """
  The device's gateway tunnels (`pq_recovery_node_gateway` § On the device):
  one `Chat.Recovery.TunnelClient` per gateway URL in the node's `urls`.

  A service of the connectivity switch under the node's condition: it runs
  while the device is online and the node may run. `refresh/0`, on
  every new endorsement, re-reads `urls` (`Chat.Recovery.TunnelClients.Sync`):
  tunnels to gateways no longer listed close, new ones open, and the others
  send the newer descriptor.

  `states/0` is each tunnel's `t:Chat.Recovery.TunnelClient.Status.t/0`, by
  gateway URL, for the owner's screen.

  The tunnels share 16 requests served at once, whatever a
  gateway sends; one more is answered `429`.

  Options go to the sync and on to each client; `:name` names the tree.
  """

  use Supervisor

  alias Chat.Recovery.TunnelClients.Sync

  @max_requests 16

  @doc """
  The tunnels as a service of the connectivity switch: an entry of
  `Chat.Recovery.Connectivity.Supervisor`'s `services:`. `node_may_run?` is the
  node's own condition.
  """
  def service(node_may_run?), do: {:tunnels, fn -> {__MODULE__, []} end, node_may_run?}

  def start_link(opts \\ []) do
    names = opts |> Keyword.get(:name, __MODULE__) |> names()

    Supervisor.start_link(__MODULE__, Keyword.put(opts, :names, names), name: names.supervisor)
  end

  @doc "Re-reads the node's `urls` and opens or closes tunnels to match, asynchronously"
  def refresh(name \\ __MODULE__),
    do: name |> names() |> Map.fetch!(:sync) |> GenServer.cast(:refresh)

  @doc "Each tunnel's state by gateway URL; none while the tunnels do not run"
  @spec states(atom()) :: %{String.t() => Chat.Recovery.TunnelClient.Status.t()}
  def states(name \\ __MODULE__), do: name |> names() |> Map.fetch!(:registry) |> select_states()

  # The registry goes away with the tunnels, between any check and the select too
  defp select_states(registry) do
    registry
    |> Registry.select([{{:"$1", :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])
    |> Map.new()
  rescue
    ArgumentError -> %{}
  end

  @impl true
  def init(opts) do
    names = Keyword.fetch!(opts, :names)

    [
      {Registry, keys: :unique, name: names.registry},
      {Task.Supervisor, name: names.tasks, max_children: @max_requests},
      {DynamicSupervisor, name: names.children, strategy: :one_for_one},
      {Sync, opts}
    ]
    |> Supervisor.init(strategy: :rest_for_one)
  end

  @doc "Process names derived from the tree's name"
  def names(name) do
    %{
      supervisor: name,
      registry: Module.concat(name, Registry),
      tasks: Module.concat(name, Tasks),
      children: Module.concat(name, Children),
      sync: Module.concat(name, Sync)
    }
  end
end
