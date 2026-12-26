defmodule Chat.Recovery.TunnelClient do
  @moduledoc """
  The device's end of one gateway tunnel (`pq_recovery_node_gateway` § The
  tunnel, § Liveness): one process per gateway URL of the node's `urls`, under
  `Chat.Recovery.TunnelClients`.

  It connects to the gateway's `/recovery/tunnel`, answers the challenge with
  the descriptor and the node key's proof, then serves each forwarded request
  through `Chat.Recovery.Node.call/2` (`Chat.Recovery.TunnelClient.Frames`), each in a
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

  Options, kept in `Chat.Recovery.TunnelClient.State`: `:url`, `:registry`,
  `:tasks`, the `Task.Supervisor` requests are served under, and `:descriptor`,
  which reads the node's descriptor (required); `:sign` and `:call`, the node's
  key and facade; `:dial`, where to connect for a gateway URL, the URL's own
  https host by default; and the timings.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.TunnelClient.Frames
  alias Chat.Recovery.TunnelClient.Socket
  alias Chat.Recovery.TunnelClient.State
  alias Chat.Recovery.TunnelClient.Status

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

    state =
      :chat
      |> Application.get_env(__MODULE__, [])
      |> Keyword.merge(opts)
      |> State.new()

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
    state = State.attempt(state)

    case Socket.connect(state.dial, state.path, state.connect_timeout) do
      {:ok, socket} ->
        %{session: session} = state = State.opened(state, socket)
        Process.send_after(self(), {:ping, session}, state.ping_every)
        Process.send_after(self(), {:registration_deadline, session}, state.registration_timeout)
        {:noreply, state}

      {:error, reason} ->
        back_off(state, reason)
    end
  end

  defp socket_message(state, message) do
    case Socket.stream(state.socket, message) do
      {:ok, socket, frames} ->
        frames
        |> Enum.reduce({:ok, State.heard(state, socket)}, &take_frame/2)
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
      {:ok, %{"error" => reason}} when is_binary(reason) -> {:ok, State.refused(state, reason)}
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
    if State.idle?(state) do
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

    delay = State.backoff_delay(state)
    Process.send_after(self(), :connect, delay)
    next_attempt_at = DateTime.add(DateTime.utc_now(), delay, :millisecond)
    Status.put(state.registry, state.url, Status.down(state.refused, next_attempt_at))

    ["tunnel to ", state.host, " is down, next attempt in ", Integer.to_string(delay), " ms: "]
    |> Enum.concat([inspect(state.refused || reason)])
    |> log(:warning)

    {:noreply, State.closed(state)}
  end

  @impl true
  def terminate(_reason, state) do
    if state.socket, do: Socket.close(state.socket)
  end
end
