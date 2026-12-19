defmodule Chat.Recovery.Gateway do
  @moduledoc """
  Gateway to custodian nodes behind NAT (`pq_recovery_node_gateway`): a device
  opens a tunnel at `GET /recovery/tunnel` and the gateway keeps it in
  `Chat.Recovery.Gateway.Tunnels`.

  Runs while `RECOVERY_GATEWAY` is `vouched` or `open`, as a service of the
  connectivity switch. Tunnels live in memory only: nothing about them is
  stored or synced, and a restart drops them.

  Configured under `config :chat, Chat.Recovery.Gateway`:

  | Key | Default |
  |---|---|
  | `:host` | the endpoint's host, with its port unless 443 |
  | `:idle_timeout` | 60 s |
  """

  use Supervisor

  alias Chat.Recovery.Config
  alias Chat.Recovery.Gateway.Tunnels

  @default_idle_timeout :timer.seconds(60)

  @doc """
  The gateway as a service of the connectivity switch: an entry of
  `Chat.Recovery.Connectivity.Supervisor`'s `services:`.
  """
  def service, do: {:gateway, fn -> {__MODULE__, []} end, fn -> Config.enabled?(:gateway) end}

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts), do: Supervisor.init([{Tunnels, opts}], strategy: :one_for_one)

  @doc "Whether tunnels are taken now"
  def running?, do: Process.whereis(Tunnels) != nil

  @doc "This gateway's name in tunnel proofs and node URLs: the host, and its port unless 443"
  def host do
    case config(:host) do
      nil -> endpoint_host()
      host -> host
    end
  end

  defp endpoint_host do
    case ChatWeb.Endpoint.struct_url() do
      %URI{host: host, port: port} when port in [nil, 443] -> host
      %URI{host: host, port: port} -> "#{host}:#{port}"
    end
  end

  @doc "The base URL the node `node_id` is reached at through the gateway `host`"
  def via_url(host, node_id), do: "https://#{host}/recovery/via/#{node_id}"

  @doc "How long a tunnel may stay silent before it is closed"
  def idle_timeout, do: config(:idle_timeout) || @default_idle_timeout

  @doc "Whom the gateway takes tunnels from: `:open` or `:vouched`"
  def policy, do: Config.gateway()

  defp config(key), do: :chat |> Application.get_env(__MODULE__, []) |> Keyword.get(key)
end
