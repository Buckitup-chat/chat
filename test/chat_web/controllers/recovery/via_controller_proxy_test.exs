defmodule ChatWeb.Recovery.ViaControllerProxyTest do
  @moduledoc """
  Who the gateway counts and logs as the client of a forwarded request, behind
  a reverse proxy and without one. No device is connected: `503` is the answer
  of a request that passed the limit. Not async: the gateway and
  `:trusted_proxies` are one per VM.
  """

  use ChatWeb.ConnCase, async: false

  import Chat.Test.RecoveryGatewayFixtures, only: [node_key: 0, put_gateway_config: 1]
  import Support.LogHelper

  alias Chat.Recovery.Gateway

  @proxy {172, 18, 0, 2}

  setup %{conn: conn} do
    previous = Application.get_env(:chat, :trusted_proxies, [])
    Application.put_env(:chat, :trusted_proxies, ["172.18.0.2"])
    on_exit(fn -> Application.put_env(:chat, :trusted_proxies, previous) end)

    put_gateway_config(host: "gw.example")
    start_supervised!({Gateway, max_requests_per_address: 2})

    %{conn: %{conn | remote_ip: @proxy}}
  end

  test "clients behind a trusted proxy have a limit each", %{conn: conn} do
    for _ <- 1..2, do: assert(503 == forwarded_status(conn, "203.0.113.7"))

    assert 429 == forwarded_status(conn, "203.0.113.7")
    assert 503 == forwarded_status(conn, "203.0.113.8")
  end

  test "IPv6 clients behind a trusted proxy count by their /64", %{conn: conn} do
    for host <- 1..2, do: assert(503 == forwarded_status(conn, "2001:db8:0:1::#{host}"))

    assert 429 == forwarded_status(conn, "2001:db8:0:1::3")
    assert 503 == forwarded_status(conn, "2001:db8:0:2::1")
  end

  test "a new forwarded address from an untrusted peer is no new limit", %{conn: conn} do
    peer = %{conn | remote_ip: {198, 51, 100, 9}}
    for host <- 1..2, do: assert(503 == forwarded_status(peer, "203.0.113.#{host}"))

    assert 429 == forwarded_status(peer, "203.0.113.3")
  end

  test "the log line names the client, not the proxy", %{conn: conn} do
    for client <- ["203.0.113.7", "2001:db8::1"] do
      log = with_debug_log(fn -> forwarded_status(conn, client) end)

      assert log =~ "from #{client} → 503"
      refute log =~ "172.18.0.2"
    end
  end

  test "the log line names an untrusted peer, not its header", %{conn: conn} do
    peer = %{conn | remote_ip: {198, 51, 100, 9}}
    log = with_debug_log(fn -> forwarded_status(peer, "203.0.113.7") end)

    assert log =~ "from 198.51.100.9 → 503"
    refute log =~ "203.0.113.7"
  end

  # Another node each time, so that only the limit per address counts
  defp forwarded_status(conn, client) do
    conn
    |> put_req_header("x-forwarded-for", client)
    |> get("/recovery/via/#{node_key().id}/health")
    |> Map.fetch!(:status)
  end
end
