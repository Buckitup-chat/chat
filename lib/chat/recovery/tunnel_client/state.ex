defmodule Chat.Recovery.TunnelClient.State do
  @moduledoc """
  What a `Chat.Recovery.TunnelClient` knows of its tunnel: its options, where
  to connect, the open connection and how the attempts went. Pure transitions;
  the client owns the messages, the timers and the socket's traffic.

  Each connection is a `session` of its own, so a message about an earlier one
  is told apart.
  """

  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Node
  alias Chat.Recovery.TunnelClient.Frames
  alias Chat.Recovery.TunnelClient.Socket
  alias Custodian.KeyStore

  # The gateway chooses its refusal text: the owner's screen and the log get this much
  @max_reason 64

  @enforce_keys [:url, :registry, :tasks, :descriptor, :host, :path, :dial, :seen_at]
  defstruct @enforce_keys ++
              [
                call: &Node.call/2,
                sign: &KeyStore.sign/1,
                ping_every: :timer.seconds(25),
                idle_timeout: :timer.seconds(60),
                retry_after: :timer.seconds(1),
                max_backoff: :timer.minutes(5),
                connect_timeout: :timer.seconds(10),
                registration_timeout: :timer.seconds(15),
                socket: nil,
                session: nil,
                registered: false,
                sent_descriptor: nil,
                refused: nil,
                failures: 0
              ]

  @type t :: %__MODULE__{
          url: String.t(),
          registry: atom(),
          tasks: atom(),
          descriptor: (-> map() | nil),
          host: String.t(),
          path: String.t(),
          dial: Socket.dial(),
          seen_at: integer(),
          call: Frames.call(),
          sign: (binary() -> binary()),
          ping_every: timeout(),
          idle_timeout: timeout(),
          retry_after: pos_integer(),
          max_backoff: pos_integer(),
          connect_timeout: timeout(),
          registration_timeout: timeout(),
          socket: Socket.t() | nil,
          session: reference() | nil,
          registered: boolean(),
          sent_descriptor: map() | nil,
          refused: String.t() | nil,
          failures: non_neg_integer()
        }

  @doc "A tunnel not connected yet, by the options of `Chat.Recovery.TunnelClient`"
  @spec new(keyword()) :: t()
  def new(opts) do
    {dial, opts} = Keyword.pop(opts, :dial, &own_https_host/1)
    uri = opts |> Keyword.fetch!(:url) |> URI.parse()

    opts
    |> Keyword.merge(
      host: Gateway.endpoint_host(uri),
      path: tunnel_path(uri),
      dial: dial.(uri),
      seen_at: now()
    )
    |> then(&struct!(__MODULE__, &1))
  end

  defp own_https_host(%URI{host: host, port: port}), do: {:https, host, port}

  # `/recovery/via/<node id>` -> `/recovery/tunnel`
  defp tunnel_path(%URI{path: path}) do
    path
    |> String.split("/")
    |> Enum.drop(-2)
    |> Enum.concat(["tunnel"])
    |> Enum.join("/")
  end

  @doc "A new attempt starts: the last one's refusal is over"
  @spec attempt(t()) :: t()
  def attempt(state), do: %{state | refused: nil, registered: false}

  @doc "Connected over `socket`, as a new session"
  @spec opened(t(), Socket.t()) :: t()
  def opened(state, socket), do: %{heard(state, socket) | session: make_ref()}

  @doc "The gateway was heard from just now, over `socket`"
  @spec heard(t(), Socket.t()) :: t()
  def heard(state, socket), do: %{state | socket: socket, seen_at: now()}

  @doc "Whether the gateway has been silent for `idle_timeout`"
  @spec idle?(t()) :: boolean()
  def idle?(state), do: now() - state.seen_at >= state.idle_timeout

  @doc "Refused by the gateway, with its `reason` cut to a length fit to show"
  @spec refused(t(), String.t()) :: t()
  def refused(state, reason), do: %{state | refused: String.slice(reason, 0, @max_reason)}

  @doc "The connection is gone, one more failure"
  @spec closed(t()) :: t()
  def closed(state),
    do: %{state | socket: nil, session: nil, registered: false, failures: state.failures + 1}

  @doc """
  Milliseconds to the next attempt: doubled with each failure up to
  `max_backoff`, with jitter
  """
  @spec backoff_delay(t()) :: non_neg_integer()
  def backoff_delay(state),
    do: (state.retry_after * 2 ** min(state.failures, 20)) |> min(state.max_backoff) |> jitter()

  # Between half the delay and all of it: tunnels of many devices do not come back at once
  defp jitter(delay), do: div(delay, 2) + :rand.uniform(div(delay, 2) + 1) - 1

  defp now, do: System.monotonic_time(:millisecond)
end
