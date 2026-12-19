defmodule Chat.Recovery.TunnelClientGatewayTest do
  @moduledoc """
  The device's tunnels against the gateway's own tunnel endpoint, and under
  the connectivity switch. Not async: the gateway registry is one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryFakeGateway
  import Chat.Test.RecoveryGatewayFixtures
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0]
  import Support.RetryHelper

  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Gateway.Forwarding
  alias Chat.Recovery.Gateway.Tunnels
  alias Chat.Recovery.TunnelClients

  @host "gw.example"
  @wait 2_000

  setup do
    key = node_key()
    descriptor = gateway_descriptor(key, create_account(), [Gateway.via_url(@host, key.id)])
    name = Module.concat(__MODULE__, "T#{System.unique_integer([:positive])}")

    %{key: key, descriptor: descriptor, name: name}
  end

  describe "with the gateway's tunnel endpoint" do
    setup ctx do
      start_supervised!(Tunnels)
      port = start_gateway(@host, real: true)
      start_supervised!({TunnelClients, tunnel_opts(ctx, port)})

      :ok
    end

    test "a client's request reaches the node and gets its answer", ctx do
      retry_until(@wait, fn -> assert Tunnels.lookup(ctx.key.id) end)

      request = %{method: "GET", path: "/shares/s1", query: "", body: %{}}

      assert Forwarding.request(ctx.key.id, request, @wait) ==
               {:ok, 404, %{"error" => "not_held"}}
    end

    test "a restarted gateway gets the node back", ctx do
      retry_until(@wait, fn -> assert Tunnels.lookup(ctx.key.id) end)

      stop_supervised!(Tunnels)
      retry_until(@wait, fn -> assert state_of(ctx).state == :connecting end)

      start_supervised!(Tunnels)
      retry_until(@wait, fn -> assert Tunnels.lookup(ctx.key.id) end)
      retry_until(@wait, fn -> assert state_of(ctx).state == :connected end)
    end
  end

  test "tunnels open when the device comes online and close when it goes offline", ctx do
    port = start_gateway(@host)
    service = {:tunnels, fn -> {TunnelClients, tunnel_opts(ctx, port)} end, fn -> true end}
    switch = Module.concat(ctx.name, Switch)

    {Connectivity.Supervisor,
     name: switch, always_online: false, online_after: 10, offline_after: 10, services: [service]}
    |> Supervisor.child_spec(id: switch)
    |> start_supervised!()

    refute_receive {:gateway_connected, @host, _socket}, 100

    send(switch, {:platform_response, {:internet, true}})
    assert_receive {:gateway_registered, @host, _id}, @wait

    send(switch, {:platform_response, {:internet, false}})
    assert_receive {:gateway_closed, @host}, @wait
    retry_until(@wait, fn -> assert TunnelClients.states(ctx.name) == %{} end)
  end

  defp tunnel_opts(ctx, port) do
    [
      name: ctx.name,
      descriptor: fn -> ctx.descriptor end,
      sign: node_signer(ctx.key),
      call: fn :holding, %{"id" => "s1"} -> {:error, :refused, :not_held} end,
      dial: fn %URI{} -> {:http, "127.0.0.1", port} end,
      retry_after: 20,
      max_backoff: 100
    ]
  end

  defp state_of(ctx), do: ctx.name |> TunnelClients.states() |> Map.values() |> List.first(%{})
end
