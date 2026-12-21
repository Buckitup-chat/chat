defmodule Chat.Test.RecoveryFakeGateway do
  @moduledoc """
  A gateway's tunnel endpoint for device tests, served by Bandit on a local
  port: it sends a challenge, checks the registration with the gateway's own
  `Chat.Recovery.Gateway.Registration`, and reports to the test process.

  Messages to the test: `{:gateway_connected, host, socket}`,
  `{:gateway_registered, host, node_id}`, `{:gateway_descriptor, host, d}`,
  `{:gateway_answer, host, answer}`, `{:gateway_ping, host}` and
  `{:gateway_closed, host}`.

  To the socket: `{:forward, frame}` pushes a forwarded request, `:close`
  closes the tunnel as a stopping gateway does.

  With `real: true` the gateway's own `Chat.Recovery.Gateway.Tunnel` serves
  instead, under the `Chat.Recovery.Gateway.Tunnels` the test started, and
  reports nothing.
  """

  @behaviour Plug

  alias __MODULE__.Socket
  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Gateway.Tunnel

  @doc """
  Serves the gateway `host` for the calling test, on `port` (any free one by
  default); `refuse:` a reason to refuse every registration with, `mute:` true
  to answer none, `on_register:` a function run before each is answered,
  `real:` see above. Returns the port.
  """
  def start_gateway(host, opts \\ []) do
    state = %{
      host: host,
      test: self(),
      refuse: Keyword.get(opts, :refuse),
      mute: Keyword.get(opts, :mute, false),
      on_register: Keyword.get(opts, :on_register, fn -> :ok end),
      real: Keyword.get(opts, :real)
    }

    plug = {__MODULE__, state}

    pid =
      {Bandit, plug: plug, ip: :loopback, port: Keyword.get(opts, :port, 0), startup_log: false}
      |> Supervisor.child_spec(id: {__MODULE__, host})
      |> ExUnit.Callbacks.start_supervised!()

    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    port
  end

  @doc "Stops the gateway `host`"
  def stop_gateway(host), do: ExUnit.Callbacks.stop_supervised!({__MODULE__, host})

  @impl Plug
  def init(state), do: state

  @impl Plug
  def call(%{request_path: "/recovery/tunnel"} = conn, state) do
    {handler, state} =
      if state.real,
        do: {Tunnel, real_state(conn, state.host)},
        else: {Socket, state}

    conn
    |> WebSockAdapter.upgrade(handler, state, timeout: :timer.minutes(1))
    |> Plug.Conn.halt()
  end

  def call(conn, _state), do: Plug.Conn.send_resp(conn, 404, "")

  defp real_state(conn, host) do
    %{
      address: Gateway.address_key(conn.remote_ip),
      host: host,
      policy: :open,
      idle_timeout: :timer.minutes(1),
      registration_timeout: :timer.seconds(10)
    }
  end

  defmodule Socket do
    @moduledoc false

    @behaviour WebSock

    alias Chat.Recovery.Gateway.Registration

    @impl true
    def init(state) do
      challenge = :crypto.strong_rand_bytes(32)
      send(state.test, {:gateway_connected, state.host, self()})

      {:push, frame(%{challenge: "0x" <> Base.encode16(challenge, case: :lower)}),
       Map.put(state, :challenge, challenge)}
    end

    @impl true
    def handle_in({text, opcode: :text}, state) do
      case Jason.decode!(text) do
        %{"sig" => _} when state.mute ->
          {:ok, state}

        %{"descriptor" => descriptor, "sig" => sig} ->
          state.on_register.()
          register(state, descriptor, sig)

        # As the gateway's own tunnel, it answers an update `ok`
        %{"descriptor" => descriptor} ->
          send(state.test, {:gateway_descriptor, state.host, descriptor})
          {:push, frame(%{ok: true}), state}

        %{"req_id" => _} = answer ->
          report(state, {:gateway_answer, state.host, answer})
      end
    end

    defp register(state, descriptor, sig) do
      gateway = %{host: state.host, policy: :open}

      case state.refuse || Registration.register(descriptor, sig, state.challenge, gateway) do
        {:ok, node} ->
          send(state.test, {:gateway_registered, state.host, node.id})
          {:push, frame(%{ok: true}), state}

        {:error, reason} ->
          {:stop, :normal, {1008, to_string(reason)}, frame(%{error: reason}), state}

        reason ->
          {:stop, :normal, {1008, reason}, frame(%{error: reason}), state}
      end
    end

    defp report(state, message) do
      send(state.test, message)
      {:ok, state}
    end

    @impl true
    def handle_control({_data, opcode: :ping}, state),
      do: report(state, {:gateway_ping, state.host})

    def handle_control(_pong, state), do: {:ok, state}

    @impl true
    def handle_info({:forward, request}, state) do
      {:push, frame(request), state}
    end

    def handle_info(:close, state), do: {:stop, :normal, {1001, "gateway stopped"}, state}

    @impl true
    def terminate(_reason, state) do
      send(state.test, {:gateway_closed, state.host})
    end

    defp frame(message), do: {:text, Jason.encode!(message)}
  end
end
