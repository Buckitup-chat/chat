defmodule Chat.Recovery.TunnelClientTest do
  @moduledoc """
  The device's tunnels against gateways served on local ports. Not async: the
  gateways check registrations against the shared sandbox.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryFakeGateway, only: [stop_gateway: 1]
  import Chat.Test.RecoveryGatewayFixtures, only: [gateway_descriptor: 3]
  import Chat.Test.RecoveryTunnelHelpers
  import Support.RetryHelper

  alias Chat.Recovery.TunnelClients

  @gw_a "gw-a.example"
  @gw_b "gw-b.example"
  @wait 2_000

  setup do: tunnel_context(__MODULE__)

  test "registers with the node's proof and serves forwarded requests through the node", ctx do
    serve(ctx, @gw_a)
    test = self()

    start_tunnels(ctx, [@gw_a],
      call: fn op, args ->
        send(test, {:called, op, args})
        {:ok, %{held: true}}
      end
    )

    assert_receive {:gateway_registered, @gw_a, node_id}, @wait
    assert node_id == ctx.key.id
    retry_until(@wait, fn -> assert match?(%{state: :connected}, state_of(ctx, @gw_a)) end)

    forward(@gw_a, %{req_id: "r1", method: "GET", path: "/shares/s1", query: "nonce=n", body: %{}})

    assert_receive {:gateway_answer, @gw_a, answer}, @wait
    assert answer == %{"req_id" => "r1", "status" => 200, "body" => %{"held" => true}}
    assert_received {:called, :holding, %{"id" => "s1", "nonce" => "n"}}
  end

  test "a refusal is shown with the gateway's reason, and tried again", ctx do
    serve(ctx, @gw_a, refuse: "limit")
    start_tunnels(ctx, [@gw_a])

    assert_receive {:gateway_closed, @gw_a}, @wait
    assert_receive {:gateway_connected, @gw_a, _socket}, @wait

    retry_until(@wait, fn ->
      assert match?(
               %{state: :refused, reason: "limit", next_attempt_at: %DateTime{}},
               state_of(ctx, @gw_a)
             )
    end)
  end

  test "a restarted gateway gets the node back, after a backoff", ctx do
    port = serve(ctx, @gw_a)
    start_tunnels(ctx, [@gw_a])
    assert_receive {:gateway_registered, @gw_a, _id}, @wait

    stop_gateway(@gw_a)
    assert_receive {:gateway_closed, @gw_a}, @wait

    retry_until(@wait, fn ->
      assert match?(%{state: :connecting, next_attempt_at: %DateTime{}}, state_of(ctx, @gw_a))
    end)

    serve(ctx, @gw_a, port: port)
    assert_receive {:gateway_registered, @gw_a, _id}, @wait
    retry_until(@wait, fn -> assert match?(%{state: :connected}, state_of(ctx, @gw_a)) end)
  end

  test "a gateway closing the tunnel gets the node back", ctx do
    serve(ctx, @gw_a)
    start_tunnels(ctx, [@gw_a])
    assert_receive {:gateway_connected, @gw_a, socket}, @wait
    assert_receive {:gateway_registered, @gw_a, _id}, @wait

    send(socket, :close)

    assert_receive {:gateway_registered, @gw_a, _id}, @wait
  end

  test "one gateway down leaves the other serving", ctx do
    serve(ctx, @gw_a)
    serve(ctx, @gw_b)
    start_tunnels(ctx, [@gw_a, @gw_b], call: fn :health, _args -> {:ok, %{ok: true}} end)
    assert_receive {:gateway_registered, @gw_a, _id}, @wait
    assert_receive {:gateway_registered, @gw_b, _id}, @wait

    stop_gateway(@gw_a)
    forward(@gw_b, %{req_id: "r2", method: "GET", path: "/health", query: "", body: %{}})

    assert_receive {:gateway_answer, @gw_b, %{"status" => 200}}, @wait
    assert %{state: :connected} = state_of(ctx, @gw_b)
    retry_until(@wait, fn -> assert state_of(ctx, @gw_a).state == :connecting end)
  end

  test "a new endorsement opens and closes tunnels to match its urls", ctx do
    serve(ctx, @gw_a)
    serve(ctx, @gw_b)
    descriptor = start_tunnels(ctx, [@gw_a])
    assert_receive {:gateway_registered, @gw_a, _id}, @wait

    endorse(ctx, descriptor, [@gw_a, @gw_b])
    assert_receive {:gateway_registered, @gw_b, _id}, @wait
    assert_receive {:gateway_descriptor, @gw_a, %{"urls" => [_, _]}}, @wait

    endorse(ctx, descriptor, [@gw_b])
    assert_receive {:gateway_closed, @gw_a}, @wait
    # The registry drops a stopped tunnel asynchronously
    retry_until(@wait, fn ->
      assert Map.keys(TunnelClients.states(ctx.name)) == [via(ctx, @gw_b)]
    end)
  end

  test "pings the gateway, and opens anew a tunnel silent past the idle timeout", ctx do
    serve(ctx, @gw_a)
    start_tunnels(ctx, [@gw_a], ping_every: 30)
    assert_receive {:gateway_ping, @gw_a}, @wait

    stop_supervised!(TunnelClients)
    serve(ctx, @gw_b)
    start_tunnels(ctx, [@gw_b], ping_every: 50, idle_timeout: 10)
    assert_receive {:gateway_registered, @gw_b, _id}, @wait
    assert_receive {:gateway_closed, @gw_b}, @wait
    assert_receive {:gateway_registered, @gw_b, _id}, @wait
  end

  test "a direct URL of the node opens no tunnel", ctx do
    descriptor = gateway_descriptor(ctx.key, ctx.operator, ["https://node.example/recovery/node"])
    start_supervised!({TunnelClients, name: ctx.name, descriptor: fn -> descriptor end})

    assert TunnelClients.states(ctx.name) == %{}
  end
end
