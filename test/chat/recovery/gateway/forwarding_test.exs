defmodule Chat.Recovery.Gateway.ForwardingTest do
  @moduledoc "Not async: the registry is one per VM."

  use ChatWeb.DataCase, async: false

  doctest Chat.Recovery.Gateway.Forwarding

  import Chat.Test.RecoveryGatewayFixtures, only: [node_key: 0]
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0]
  import Chat.Test.RecoveryTunnelDevice, only: [start_device: 3]

  alias Chat.Recovery.Gateway.Forwarding
  alias Chat.Recovery.Gateway.Tunnels

  @request %{method: "GET", path: "/health", query: "", body: %{}}

  setup do
    start_supervised!(Tunnels)
    %{key: node_key(), operator: create_account()}
  end

  test "answers the device's status and body", ctx do
    start_device(ctx.key, ctx.operator, fn _frame -> {200, %{"secrets" => 0}} end)

    assert {:ok, 200, %{"secrets" => 0}} == Forwarding.request(ctx.key.id, @request, 1_000)
  end

  test "a late answer is dropped, not left for the next request", ctx do
    start_device(ctx.key, ctx.operator, fn _frame ->
      Process.sleep(100)
      {200, %{"late" => true}}
    end)

    assert {:error, :timeout} == Forwarding.request(ctx.key.id, @request, 20)

    Process.sleep(200)
    refute_received _any
  end

  test "a tunnel that closes before answering is no tunnel", ctx do
    start_device(ctx.key, ctx.operator, fn _frame -> exit(:normal) end)

    assert {:error, :no_tunnel} == Forwarding.request(ctx.key.id, @request, 1_000)
  end

  test "only the node's public routes are forwarded" do
    assert Forwarding.node_route?("GET", ["health"])
    assert Forwarding.node_route?("GET", ["info"])
    assert Forwarding.node_route?("POST", ["shares"])
    assert Forwarding.node_route?("GET", ["shares", "0x01"])
    assert Forwarding.node_route?("POST", ["shares", "0x01", "release"])

    refute Forwarding.node_route?("GET", ["endorsement", "draft"])
    refute Forwarding.node_route?("POST", ["endorsement"])
    refute Forwarding.node_route?("DELETE", ["shares", "0x01"])
    refute Forwarding.node_route?("GET", ["shares", "0x01", "release"])
    refute Forwarding.node_route?("GET", ["shares", "x/../../endorsement/draft"])
    refute Forwarding.node_route?("POST", ["shares", "x?y=1", "release"])
    refute Forwarding.node_route?("GET", ["shares", "0x01\n"])
  end
end
