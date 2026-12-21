defmodule Chat.Recovery.TunnelClientFailuresTest do
  @moduledoc """
  The device's tunnels against gateways and node answers that misbehave. Not
  async: the gateways check registrations against the shared sandbox.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryTunnelHelpers
  import Support.RetryHelper

  alias Chat.Recovery.TunnelClients

  @gw "gw-a.example"
  @other_gw "gw-b.example"
  @wait 2_000
  @health %{req_id: "r1", method: "GET", path: "/health", query: "", body: %{}}

  setup do: tunnel_context(__MODULE__)

  test "a request over the cap is answered 429 at once", ctx do
    serve(ctx, @gw)
    start_tunnels(ctx, [@gw], call: fn :health, _args -> Process.sleep(:infinity) end)
    assert_receive {:gateway_registered, @gw, _id}, @wait
    assert_receive {:gateway_connected, @gw, socket}

    for i <- 1..17, do: send(socket, {:forward, %{@health | req_id: "r#{i}"}})

    assert_receive {:gateway_answer, @gw, answer}, @wait
    assert answer == %{"req_id" => "r17", "status" => 429, "body" => %{"error" => "busy"}}
    refute_receive {:gateway_answer, @gw, _}, 50
  end

  test "an answer that does not encode is a 500, and the tunnel stays up", ctx do
    serve(ctx, @gw)
    start_tunnels(ctx, [@gw], call: fn :health, _args -> {:ok, %{bad: <<255>>}} end)
    assert_receive {:gateway_registered, @gw, _id}, @wait

    forward(@gw, @health)

    assert_receive {:gateway_answer, @gw, answer}, @wait
    assert answer == %{"req_id" => "r1", "status" => 500, "body" => %{"error" => "internal"}}
    refute_received {:gateway_closed, @gw}
    assert %{state: :connected} = state_of(ctx, @gw)
  end

  test "a gateway that never answers the registration is dialled again", ctx do
    serve(ctx, @gw, mute: true)
    start_tunnels(ctx, [@gw], registration_timeout: 50, ping_every: 10)

    assert_receive {:gateway_closed, @gw}, @wait
    assert_receive {:gateway_connected, @gw, _first}, @wait
    assert_receive {:gateway_connected, @gw, _second}, @wait
  end

  test "a long refusal is shown cut", ctx do
    serve(ctx, @gw, refuse: String.duplicate("r", 100))
    start_tunnels(ctx, [@gw])

    retry_until(@wait, fn -> assert match?(%{state: :refused}, state_of(ctx, @gw)) end)
    assert state_of(ctx, @gw).reason == String.duplicate("r", 64)
  end

  test "a descriptor endorsed during the registration is sent after it", ctx do
    test = self()
    serve(ctx, @other_gw)

    serve(ctx, @gw,
      on_register: fn ->
        send(test, {:registering, self()})
        receive do: (:go_on -> :ok)
      end
    )

    descriptor = start_tunnels(ctx, [@gw])
    assert_receive {:registering, gateway}, @wait
    endorse(ctx, descriptor, [@gw, @other_gw])
    # The sync has passed the change on: the client drops it, not registered yet
    ctx.name |> TunnelClients.names() |> Map.fetch!(:sync) |> :sys.get_state()
    send(gateway, :go_on)

    assert_receive {:gateway_descriptor, @gw, %{"urls" => [_, _]}}, @wait
    refute_receive {:gateway_descriptor, @gw, _}, 50
  end

  test "a descriptor update leaves the tunnel connected since its registration", ctx do
    serve(ctx, @gw)
    serve(ctx, @other_gw)
    descriptor = start_tunnels(ctx, [@gw], call: fn :health, _args -> {:ok, %{}} end)
    assert_receive {:gateway_registered, @gw, _id}, @wait
    retry_until(@wait, fn -> assert match?(%{state: :connected}, state_of(ctx, @gw)) end)
    connected = state_of(ctx, @gw)

    endorse(ctx, descriptor, [@gw, @other_gw])
    assert_receive {:gateway_descriptor, @gw, _}, @wait
    # Answered after the update's `ok`, which the gateway sent first
    forward(@gw, @health)
    assert_receive {:gateway_answer, @gw, _}, @wait

    assert state_of(ctx, @gw) == connected
  end

  test "the backoff goes on growing until a tunnel has stayed up", ctx do
    serve(ctx, @gw)
    start_tunnels(ctx, [@gw], retry_after: 1, max_backoff: 500)

    for failures <- 0..2 do
      assert_receive {:gateway_connected, @gw, socket}, @wait
      assert_receive {:gateway_registered, @gw, _id}, @wait
      retry_until(@wait, fn -> assert match?(%{state: :connected}, state_of(ctx, @gw)) end)
      assert failures(ctx, @gw) == failures
      send(socket, :close)
      assert_receive {:gateway_closed, @gw}, @wait
    end

    assert_receive {:gateway_registered, @gw, _id}, @wait
    retry_until(@wait, fn -> assert failures(ctx, @gw) == 0 end)
  end

  defp failures(ctx, host), do: ctx |> client(host) |> :sys.get_state() |> Map.fetch!(:failures)

  test "a gateway unlisted and listed again at once gets its tunnel back", ctx do
    serve(ctx, @gw)
    descriptor = start_tunnels(ctx, [@gw])
    assert_receive {:gateway_registered, @gw, _id}, @wait

    # Holds back the registry's clean-up, so the stopped client is still listed
    registry = TunnelClients.names(ctx.name).registry
    cleaner = Module.concat(registry, "PIDPartition0")
    :sys.suspend(cleaner)

    endorse(ctx, descriptor, [])
    assert_receive {:gateway_closed, @gw}, @wait
    endorse(ctx, descriptor, [@gw])

    assert_receive {:gateway_registered, @gw, _id}, @wait
    :sys.resume(cleaner)
  end

  defp client(ctx, host) do
    [{pid, _status}] =
      ctx.name
      |> TunnelClients.names()
      |> Map.fetch!(:registry)
      |> Registry.lookup(via(ctx, host))

    pid
  end
end
