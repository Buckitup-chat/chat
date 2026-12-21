defmodule Chat.Recovery.TunnelClient do
  @moduledoc """
  The device's end of one gateway tunnel (`pq_recovery_node_gateway` § The
  tunnel, § Liveness): one process per gateway URL of the node's `urls`, under
  `Chat.Recovery.TunnelClients`.

  It connects to the gateway's `/recovery/tunnel`, answers the challenge with
  the descriptor and the node key's proof, then serves each forwarded request
  through `Custodian.call/2` (`Chat.Recovery.TunnelClient.Frames`), each in a
  task of its own, so a slow call holds up neither pings nor other requests.
  While the tasks supervisor is full, a request is answered `429` at once.

  It pings every `ping_every` (25 s) and closes a tunnel silent for
  `idle_timeout` (60 s), or not registered within `registration_timeout`
  (15 s). A tunnel that fails, closes or is refused opens again after an
  exponential backoff from `retry_after` (1 s) to `max_backoff` (5 min), with
  jitter, and registers anew. The backoff starts over once a registered tunnel
  has stayed up for `max_backoff`: a gateway that accepts and drops at once is
  not dialled every second.

  Its `t:Chat.Recovery.TunnelClient.Status.t/0`, for the owner's screen, is its value in the registry.

  Options: `:url`, `:registry` and `:tasks`, the `Task.Supervisor` requests
  are served under (required); `:descriptor`, `:sign` and
  `:call`, the node's descriptor, key and facade; `:dial`, where to connect
  for a gateway URL, the URL's own https host by default; and the timings.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Gateway
  alias Chat.Recovery.TunnelClient.Frames
  alias Chat.Recovery.TunnelClient.Socket
  alias Chat.Recovery.TunnelClient.Status

  # The gateway chooses its refusal text: the owner's screen and the log get this much
  @max_reason 64

  @defaults [
    ping_every: :timer.seconds(25),
    idle_timeout: :timer.seconds(60),
    retry_after: :timer.seconds(1),
    max_backoff: :timer.minutes(5),
    connect_timeout: :timer.seconds(10),
    registration_timeout: :timer.seconds(15),
    call: &Custodian.call/2,
    sign: &Custodian.KeyStore.AdminDb.sign/1,
    descriptor: &Chat.Recovery.TunnelClients.Sync.own_descriptor/0
  ]

  def child_spec(opts),
    do: %{id: {__MODULE__, Keyword.fetch!(opts, :url)}, start: {__MODULE__, :start_link, [opts]}}

  def start_link(opts) do
    name =
      {:via, Registry,
       {Keyword.fetch!(opts, :registry), Keyword.fetch!(opts, :url), Status.connecting(nil)}}

    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Sends the node's newer descriptor over the tunnel, if it is registered"
  def descriptor_changed(pid), do: send(pid, :descriptor_changed)

  @impl true
  def init(opts) do
    # For `terminate/2`: the gateway learns of the close at once
    Process.flag(:trap_exit, true)

    config =
      @defaults
      |> Keyword.merge(Application.get_env(:chat, __MODULE__, []))
      |> Keyword.merge(opts)
      |> Map.new()

    uri = URI.parse(config.url)
    dial = Map.get(config, :dial, fn %URI{host: host, port: port} -> {:https, host, port} end)

    state =
      Map.merge(config, %{
        host: Gateway.endpoint_host(uri),
        path:
          uri.path
          |> String.split("/")
          |> Enum.drop(-2)
          |> Enum.concat(["tunnel"])
          |> Enum.join("/"),
        dial: dial.(uri),
        socket: nil,
        session: nil,
        registered: false,
        sent_descriptor: nil,
        refused: nil,
        failures: 0,
        seen_at: now()
      })

    {:ok, state, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state), do: connect(state)

  @impl true
  def handle_info(message, state) do
    case message do
      :connect ->
        connect(state)

      {:ping, session} when session == state.session ->
        ping(state)

      {:answer, session, json} when session == state.session ->
        state |> push({:text, json}) |> after_frames()

      {:registration_deadline, session} when session == state.session and not state.registered ->
        back_off(state, :registration_timeout)

      {:stayed_up, session} when session == state.session ->
        {:noreply, %{state | failures: 0}}

      :descriptor_changed when state.registered ->
        state |> push_newer_descriptor() |> after_frames()

      # Of a tunnel closed since, or past its registration
      {kind, _session} when kind in [:ping, :registration_deadline, :stayed_up] ->
        {:noreply, state}

      {:answer, _session, _json} ->
        {:noreply, state}

      # `accepted/1` sends it
      :descriptor_changed ->
        {:noreply, state}

      _ when state.socket != nil ->
        socket_message(state, message)

      _ ->
        {:noreply, state}
    end
  end

  defp connect(state) do
    state = %{state | refused: nil, registered: false}

    case Socket.connect(state.dial, state.path, state.connect_timeout) do
      {:ok, socket} ->
        session = make_ref()
        Process.send_after(self(), {:ping, session}, state.ping_every)
        Process.send_after(self(), {:registration_deadline, session}, state.registration_timeout)
        {:noreply, %{state | socket: socket, session: session, seen_at: now()}}

      {:error, reason} ->
        back_off(state, reason)
    end
  end

  defp socket_message(state, message) do
    case Socket.stream(state.socket, message) do
      {:ok, socket, frames} ->
        frames
        |> Enum.reduce({:ok, %{state | socket: socket, seen_at: now()}}, &take_frame/2)
        |> after_frames()

      {:error, socket, reason} ->
        back_off(%{state | socket: socket}, reason)

      :unknown ->
        {:noreply, state}
    end
  end

  defp take_frame(_frame, {:closed, _state, _reason} = closed), do: closed

  defp take_frame(frame, {:ok, state}) do
    case frame do
      {:text, json} -> json |> Jason.decode() |> take_message(state)
      {:ping, data} -> push(state, {:pong, data})
      {:pong, _data} -> {:ok, state}
      {:close, code, reason} -> {:closed, state, {:closed, code, reason}}
      _ -> {:closed, state, :malformed}
    end
  end

  defp take_message(message, state) do
    case message do
      {:ok, %{"challenge" => "0x" <> hex}} when not state.registered -> register(state, hex)
      {:ok, %{"ok" => true}} when not state.registered -> accepted(state)
      # A descriptor update is answered `ok` too
      {:ok, %{"ok" => true}} -> {:ok, state}
      {:ok, %{"error" => reason}} when is_binary(reason) -> {:ok, refused(state, reason)}
      {:ok, %{"req_id" => _} = request} when state.registered -> serve(state, request)
      _ -> {:closed, state, :malformed}
    end
  end

  defp register(state, hex) do
    case Base.decode16(hex, case: :mixed) do
      {:ok, challenge} ->
        descriptor = state.descriptor.()
        registration = Frames.registration(descriptor, challenge, state.host, state.sign)
        push_json(%{state | sent_descriptor: descriptor}, registration)

      :error ->
        {:closed, state, :malformed}
    end
  end

  defp accepted(state) do
    ["registered at ", state.host] |> log(:info)
    Status.put(state.registry, state.url, Status.connected())
    Process.send_after(self(), {:stayed_up, state.session}, state.max_backoff)

    push_newer_descriptor(%{state | registered: true})
  end

  defp push_newer_descriptor(state) do
    case state.descriptor.() do
      sent when sent == state.sent_descriptor ->
        {:ok, state}

      descriptor ->
        push_json(%{state | sent_descriptor: descriptor}, %{descriptor: descriptor})
    end
  end

  defp refused(state, reason), do: %{state | refused: String.slice(reason, 0, @max_reason)}

  defp serve(state, request) do
    client = self()
    session = state.session
    call = state.call

    # Tagged with the session: an answer that outlives its tunnel is dropped
    state.tasks
    |> Task.Supervisor.start_child(fn ->
      send(client, {:answer, session, Frames.answer_json(request, call)})
    end)
    |> case do
      {:ok, _pid} -> {:ok, state}
      {:error, :max_children} -> push_json(state, Frames.busy(request))
    end
  end

  defp ping(state) do
    if now() - state.seen_at >= state.idle_timeout do
      back_off(state, :idle)
    else
      Process.send_after(self(), {:ping, state.session}, state.ping_every)
      state |> push({:ping, ""}) |> after_frames()
    end
  end

  defp push_json(state, message), do: push(state, {:text, Jason.encode!(message)})

  defp push(state, frame) do
    case Socket.send_frame(state.socket, frame) do
      {:ok, socket} -> {:ok, %{state | socket: socket}}
      {:error, socket, reason} -> {:closed, %{state | socket: socket}, reason}
    end
  end

  defp after_frames({:ok, state}), do: {:noreply, state}
  defp after_frames({:closed, state, reason}), do: back_off(state, reason)

  defp back_off(state, reason) do
    if state.socket, do: Socket.close(state.socket)

    delay =
      (state.retry_after * 2 ** min(state.failures, 20)) |> min(state.max_backoff) |> jitter()

    Process.send_after(self(), :connect, delay)
    next_attempt_at = DateTime.add(DateTime.utc_now(), delay, :millisecond)
    Status.put(state.registry, state.url, Status.down(state.refused, next_attempt_at))

    ["tunnel to ", state.host, " is down, next attempt in ", Integer.to_string(delay), " ms: "]
    |> Enum.concat([inspect(state.refused || reason)])
    |> log(:warning)

    {:noreply,
     %{state | socket: nil, session: nil, registered: false, failures: state.failures + 1}}
  end

  # Between half the delay and all of it: tunnels of many devices do not come back at once
  defp jitter(delay), do: div(delay, 2) + :rand.uniform(div(delay, 2) + 1) - 1

  @impl true
  def terminate(_reason, state) do
    if state.socket, do: Socket.close(state.socket)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
