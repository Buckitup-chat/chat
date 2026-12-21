defmodule Chat.Recovery.TunnelClients.Sync do
  @moduledoc """
  Keeps one `Chat.Recovery.TunnelClient` running per gateway URL of the node's
  descriptor (`Custodian.NodeUrl.gateway?/1`), at start and on each
  `Chat.Recovery.TunnelClients.refresh/0`. A direct URL of the node needs no
  tunnel.
  """

  use GenServer

  alias Chat.Recovery.TunnelClient
  alias Custodian.Endorsement
  alias Custodian.NodeUrl

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :names).sync)

  @doc "The node's endorsed descriptor, as its own `/info` serves it; `nil` before one is in force"
  @spec own_descriptor() :: map() | nil
  def own_descriptor do
    case Endorsement.descriptor() do
      {:ok, %{node_sig: sig} = descriptor} when sig != nil -> descriptor
      _ -> nil
    end
  end

  @impl true
  def init(opts) do
    {names, opts} = Keyword.pop!(opts, :names)
    opts = opts |> Keyword.delete(:name) |> Keyword.put_new(:descriptor, &own_descriptor/0)

    {:ok,
     %{
       names: names,
       client_opts: Keyword.merge(opts, registry: names.registry, tasks: names.tasks)
     }, {:continue, :sync}}
  end

  @impl true
  def handle_continue(:sync, state), do: sync(state)

  @impl true
  def handle_cast(:refresh, state), do: sync(state)

  defp sync(state) do
    descriptor = Keyword.fetch!(state.client_opts, :descriptor)
    wanted = gateway_urls(descriptor.())
    running = state |> running() |> Map.new()

    running
    |> Enum.reject(fn {url, _pid} -> url in wanted end)
    |> Enum.each(fn {_url, pid} ->
      DynamicSupervisor.terminate_child(state.names.children, pid)
    end)

    wanted
    |> Enum.each(fn url ->
      case running do
        %{^url => pid} -> TunnelClient.descriptor_changed(pid)
        _ -> start(state, url)
      end
    end)

    {:noreply, state}
  end

  defp gateway_urls(%{urls: urls}) when is_list(urls),
    do: urls |> Enum.filter(&NodeUrl.gateway?/1) |> Enum.uniq()

  defp gateway_urls(%{"urls" => urls}), do: gateway_urls(%{urls: urls})
  defp gateway_urls(_none), do: []

  # The registry drops a stopped client asynchronously: a dead pid is not running
  defp running(state) do
    state.names.registry
    |> Registry.select([{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.filter(fn {_url, pid} -> Process.alive?(pid) end)
  end

  defp start(state, url) do
    {:ok, _pid} =
      DynamicSupervisor.start_child(
        state.names.children,
        {TunnelClient, Keyword.put(state.client_opts, :url, url)}
      )
  end
end
