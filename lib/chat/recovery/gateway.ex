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
  | `:host` | the endpoint's https host, with its port unless 443; required when the endpoint URL is not https |
  | `:idle_timeout` | 60 s |
  | `:registration_timeout` | 10 s: a socket that has not registered by then is closed |

  The host is resolved once, at start: a config that names none fails the
  gateway service instead of every upgrade.
  """

  use Supervisor

  alias Chat.Recovery.Config
  alias Chat.Recovery.Gateway.Tunnels

  @default_idle_timeout :timer.seconds(60)
  @default_registration_timeout :timer.seconds(10)
  @host_key {__MODULE__, :host}

  @doc """
  The gateway as a service of the connectivity switch: an entry of
  `Chat.Recovery.Connectivity.Supervisor`'s `services:`.
  """
  def service, do: {:gateway, fn -> {__MODULE__, []} end, fn -> Config.enabled?(:gateway) end}

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    :persistent_term.put(@host_key, config(:host) || endpoint_host(ChatWeb.Endpoint.struct_url()))

    Supervisor.init([{Tunnels, opts}], strategy: :one_for_one)
  end

  @doc "Whether tunnels are taken now"
  def running?, do: Process.whereis(Tunnels) != nil

  @doc """
  This gateway's name in tunnel proofs and node URLs, as resolved when the
  gateway started
  """
  def host, do: :persistent_term.get(@host_key)

  @doc """
  The gateway's name from the endpoint URL `url`: its https host, with its port
  unless 443. Nodes are reached over https only, so any other scheme raises.
  """
  @spec endpoint_host(URI.t()) :: String.t()
  def endpoint_host(url) do
    case url do
      %URI{scheme: "https", host: host, port: port} when port in [nil, 443] ->
        host

      %URI{scheme: "https", host: host, port: port} ->
        "#{host}:#{port}"

      %URI{} ->
        raise ArgumentError,
              "the endpoint URL #{url} is not https: set config :chat, #{inspect(__MODULE__)}, host:"
    end
  end

  @doc "The base URL the node `node_id` is reached at through the gateway `host`"
  def via_url(host, node_id), do: "https://#{host}/recovery/via/#{node_id}"

  @doc "How long a tunnel may stay silent before it is closed"
  def idle_timeout, do: config(:idle_timeout) || @default_idle_timeout

  @doc "How long a socket may take to register before it is closed"
  def registration_timeout, do: config(:registration_timeout) || @default_registration_timeout

  @doc "Whom the gateway takes tunnels from: `:open` or `:vouched`"
  def policy, do: Config.gateway()

  defp config(key), do: :chat |> Application.get_env(__MODULE__, []) |> Keyword.get(key)
end
