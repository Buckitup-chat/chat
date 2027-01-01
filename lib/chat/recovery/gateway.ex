defmodule Chat.Recovery.Gateway do
  @moduledoc """
  Gateway to custodian nodes behind NAT (`pq_recovery_node_gateway`): a device
  opens a tunnel at `GET /recovery/tunnel` and the gateway keeps it in
  `Chat.Recovery.Gateway.Tunnels`; clients reach the node at
  `/recovery/via/:node_id/*` (`Chat.Recovery.Gateway.Forwarding`).

  Runs while `RECOVERY_GATEWAY` is `vouched` or `open`, as a service of the
  connectivity switch. Under `vouched` it also runs `Chat.Recovery.Gateway.Gating`,
  which closes tunnels whose vouch is revoked. Tunnels live in memory only: nothing about them is
  stored or synced, and a restart drops them.

  Configured under `config :chat, Chat.Recovery.Gateway`:

  | Key | Default |
  |---|---|
  | `:host` | the endpoint's https host, with its port unless 443; required when the endpoint URL is not https |
  | `:idle_timeout` | 60 s |
  | `:registration_timeout` | 10 s: a socket that has not registered by then is closed |
  | `:max_total` | 1,000 tunnels |
  | `:max_per_address` | 10 tunnels per client address (`address_key/1`), proven or not |
  | `:max_unproven` | 100 tunnels of nodes whose operator is not proven |
  | `:max_per_operator` | 5 tunnels per proven operator |
  | `:max_requests_per_node` | 60 forwarded requests per node per minute |
  | `:max_requests_per_address` | 30 forwarded requests per client address per minute |
  | `:max_body` | 64 KiB of a forwarded request's body |
  | `:answer_timeout` | 20 s for the device to answer a forwarded request |

  The host is resolved once, at start: a config that names none fails the
  gateway service instead of every upgrade. The endpoint's URL is known once the
  endpoint has started, so `Chat.Application` starts the services after it.
  """

  use Supervisor

  alias Chat.Recovery.Config
  alias Chat.Recovery.Gateway.Gating
  alias Chat.Recovery.Gateway.RateLimiter
  alias Chat.Recovery.Gateway.Tunnels

  @default_idle_timeout :timer.seconds(60)
  @default_registration_timeout :timer.seconds(10)
  @default_answer_timeout :timer.seconds(20)
  @default_max_body 64 * 1024
  @host_key {__MODULE__, :host}
  @limits [:max_total, :max_per_address, :max_unproven, :max_per_operator]
  @request_limits [:max_requests_per_node, :max_requests_per_address]

  @doc """
  The gateway as a service of the connectivity switch: an entry of
  `Chat.Recovery.Connectivity.Supervisor`'s `services:`.
  """
  def service, do: {:gateway, fn -> {__MODULE__, []} end, fn -> Config.enabled?(:gateway) end}

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    :persistent_term.put(@host_key, config(:host) || endpoint_host(ChatWeb.Endpoint.struct_url()))

    config = Application.get_env(:chat, __MODULE__, [])
    limits = config |> Keyword.take(@limits) |> Keyword.merge(Keyword.take(opts, @limits))
    request_limits = config |> Keyword.merge(opts) |> Keyword.take(@request_limits)

    # `running?/0` looks at `Tunnels`: what a forwarded request needs starts
    # before it and stops after it
    Supervisor.init([{RateLimiter, request_limits}, {Tunnels, limits} | gating(policy())],
      strategy: :one_for_one
    )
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

  @doc """
  The client address `ip` as tunnel limits count it: an IPv4 address as is
  (an IPv4-mapped IPv6 one too), any other IPv6 address by its /64 prefix,
  since one host gets a whole /64.

      iex> Chat.Recovery.Gateway.address_key({1, 2, 3, 4})
      {1, 2, 3, 4}
      iex> Chat.Recovery.Gateway.address_key({0, 0, 0, 0, 0, 0xFFFF, 0x0102, 0x0304})
      {1, 2, 3, 4}
      iex> Chat.Recovery.Gateway.address_key({0x2001, 0xDB8, 1, 2, 3, 4, 5, 6})
      {:v6, 0x2001, 0xDB8, 1, 2}
  """
  @spec address_key(:inet.ip_address()) :: Tunnels.address()
  def address_key(ip) do
    case ip do
      {_, _, _, _} -> ip
      {0, 0, 0, 0, 0, 0xFFFF, hi, lo} -> {div(hi, 256), rem(hi, 256), div(lo, 256), rem(lo, 256)}
      {a, b, c, d, _, _, _, _} -> {:v6, a, b, c, d}
    end
  end

  @doc "The base URL the node `node_id` is reached at through the gateway `host`"
  def via_url(host, node_id), do: "https://#{host}/recovery/via/#{node_id}"

  @doc "How long a tunnel may stay silent before it is closed"
  def idle_timeout, do: config(:idle_timeout) || @default_idle_timeout

  @doc "How long a socket may take to register before it is closed"
  def registration_timeout, do: config(:registration_timeout) || @default_registration_timeout

  @doc "How long a forwarded request waits for the device's answer"
  def answer_timeout, do: config(:answer_timeout) || @default_answer_timeout

  @doc "The largest body of a forwarded request, in bytes"
  def max_body, do: config(:max_body) || @default_max_body

  @doc "Whom the gateway takes tunnels from: `:open` or `:vouched`"
  def policy, do: Config.gateway()

  defp gating(:vouched), do: [Gating]
  defp gating(_open), do: []

  defp config(key), do: :chat |> Application.get_env(__MODULE__, []) |> Keyword.get(key)
end
