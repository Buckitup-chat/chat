defmodule Chat.Recovery.Gateway.Tunnel do
  @moduledoc """
  The gateway's end of one tunnel, a `WebSock` handler
  (`pq_recovery_node_gateway` § The tunnel).

  Text frames carry JSON:

  | From | Frame |
  |---|---|
  | gateway, on connect | `{"challenge": "0x…"}`: 32 random bytes |
  | device | `{"descriptor": {…}, "sig": "0x…"}`: registration |
  | device, once registered | `{"descriptor": {…}}`: a newer descriptor |
  | gateway | `{"ok": true}` or `{"error": reason}`, and then it closes |
  | gateway, once registered | `{"req_id", "method", "path", "query", "body"}`: a forwarded request |
  | device | `{"req_id", "status", "body"}`: its answer |

  A forwarded request comes as `{:forward, reply_to, request, timeout}` from
  `Chat.Recovery.Gateway.Forwarding`; the answer goes to `reply_to` as
  `{reply_to, status, body}`. An answer later than `timeout`, or to no request
  of this socket, is dropped.

  A socket that has not registered within `registration_timeout` is closed
  with `1008 timeout`. A registered tunnel silent for `idle_timeout` (any
  frame counts, pings included) is closed, as is one replaced by a newer
  registration of its node, or refused by `{:refuse, reason}` once the gateway
  re-checks it (`Chat.Recovery.Gateway.Gating`). Any socket closes when the
  gateway stops: it watches `Tunnels` from the start.
  """

  @behaviour WebSock

  alias Chat.Recovery.Gateway.Gating
  alias Chat.Recovery.Gateway.Registration
  alias Chat.Recovery.Gateway.Tunnels

  @impl true
  def init(
        %{address: _, host: _, policy: _, idle_timeout: idle, registration_timeout: timeout} =
          opts
      ) do
    # Before the first claim: a registry restarted after it would hold no entry for us
    tunnels_ref = Process.monitor(Tunnels)
    Process.send_after(self(), :registration_deadline, timeout)
    schedule_idle_check(idle)
    challenge = :crypto.strong_rand_bytes(32)

    state =
      Map.merge(opts, %{
        challenge: challenge,
        node_id: nil,
        pending: %{},
        seen_at: now(),
        tunnels_ref: tunnels_ref
      })

    {:push, frame(%{challenge: "0x" <> Base.encode16(challenge, case: :lower)}), state}
  end

  @impl true
  def handle_in({text, opcode: :text}, state) do
    state = %{state | seen_at: now()}

    case {state.node_id, Jason.decode(text)} do
      {nil, {:ok, %{"descriptor" => descriptor, "sig" => sig}}} ->
        descriptor |> Registration.register(sig, state.challenge, gateway(state)) |> accept(state)

      {node_id, {:ok, %{"descriptor" => descriptor}}} when node_id != nil ->
        descriptor |> Registration.update(node_id, gateway(state)) |> accept(state)

      {node_id, {:ok, %{"req_id" => req_id, "status" => status} = answer}}
      when node_id != nil and status in 100..599 ->
        {:ok, answer(state, req_id, status, answer["body"])}

      _ ->
        refuse(:malformed, state)
    end
  end

  def handle_in({_binary, opcode: :binary}, state), do: refuse(:malformed, state)

  defp answer(state, req_id, status, body) do
    case Map.pop(state.pending, req_id) do
      {nil, _pending} ->
        state

      {reply_to, pending} ->
        send(reply_to, {reply_to, status, body})
        %{state | pending: pending}
    end
  end

  @impl true
  def handle_control(_ping_or_pong, state), do: {:ok, %{state | seen_at: now()}}

  @impl true
  def handle_info(message, state) do
    case message do
      :idle_check ->
        check_idle(state)

      :registration_deadline when is_nil(state.node_id) ->
        {:stop, :normal, {1008, "timeout"}, state}

      {:forward, reply_to, request, timeout} when state.node_id != nil ->
        forward(state, reply_to, request, timeout)

      {:forward_expired, req_id} ->
        {:ok, %{state | pending: Map.delete(state.pending, req_id)}}

      :tunnel_replaced ->
        {:stop, :normal, {1000, "replaced"}, state}

      {:refuse, reason} when state.node_id != nil ->
        refuse(reason, state)

      {:DOWN, ref, :process, _tunnels, _reason} when ref == state.tunnels_ref ->
        {:stop, :normal, {1001, "gateway stopped"}, state}

      _ ->
        {:ok, state}
    end
  end

  defp forward(state, reply_to, request, timeout) do
    req_id = 16 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
    Process.send_after(self(), {:forward_expired, req_id}, timeout)

    frame = request |> Map.take([:method, :path, :query, :body]) |> Map.put(:req_id, req_id)

    {:push, frame(frame), %{state | pending: Map.put(state.pending, req_id, reply_to)}}
  end

  defp accept({:ok, node}, state) do
    with :ok <- claim(state, node),
         :ok <- still_vouched(state.policy, node) do
      {:push, frame(%{ok: true}), %{state | node_id: node.id}}
    else
      # A newer socket has the id: this one closes quietly
      {:error, :replaced} -> {:stop, :normal, {1000, "replaced"}, state}
      {:error, reason} -> refuse(reason, state)
    end
  end

  defp accept({:error, reason}, state), do: refuse(reason, state)

  defp claim(%{node_id: nil, address: address}, node),
    do: Tunnels.claim(node.id, bucket(node), address)

  defp claim(_registered, node), do: Tunnels.reclaim(node.id, bucket(node))

  # A vouch revoked since the registration was checked: a re-check made before the
  # claim did not see this tunnel. One revoked from here on finds it in the table
  defp still_vouched(:open, _node), do: :ok

  defp still_vouched(:vouched, node),
    do: if(Gating.vouched?(node.operator), do: :ok, else: {:error, :not_vouched})

  defp bucket(%{proven: true, operator: operator}), do: {:operator, operator}
  defp bucket(%{proven: false}), do: {:unproven, :all}

  defp gateway(state), do: Map.take(state, [:host, :policy])

  defp refuse(reason, state),
    do: {:stop, :normal, {1008, Atom.to_string(reason)}, frame(%{error: reason}), state}

  defp check_idle(state) do
    case state.seen_at + state.idle_timeout - now() do
      left when left <= 0 ->
        {:stop, :normal, {1000, "idle"}, state}

      left ->
        schedule_idle_check(left)
        {:ok, state}
    end
  end

  defp schedule_idle_check(after_ms), do: Process.send_after(self(), :idle_check, after_ms)

  defp frame(message), do: {:text, Jason.encode!(message)}

  defp now, do: System.monotonic_time(:millisecond)
end
