defmodule ChatWeb.Recovery.TunnelControllerTest do
  @moduledoc "Not async: the gateway is one per VM, and a test sets :trusted_proxies."

  use ChatWeb.ConnCase, async: false

  import Chat.Test.RecoveryGatewayFixtures, only: [put_gateway_config: 1]
  import Chat.Test.TrustedProxies

  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Gateway.Tunnel

  test "answers 404 while no gateway runs here", %{conn: conn} do
    assert json_response(get(conn, "/recovery/tunnel"), 404) == %{"error" => "not_found"}
  end

  test "upgrades a WebSocket request while the gateway runs", %{conn: conn} do
    start_gateway()

    conn = conn |> upgrade_request() |> get("/recovery/tunnel")

    assert conn.state == :upgraded
    assert_received {_, :upgrade, {:websocket, {Tunnel, %{address: address}, _}}}
    assert address == Gateway.address_key({127, 0, 0, 1})
  end

  test "behind a trusted proxy, the tunnel counts the forwarded client", %{conn: conn} do
    trust_proxies(["127.0.0.1"])
    start_gateway()

    conn
    |> upgrade_request()
    |> put_req_header("x-forwarded-for", "203.0.113.7")
    |> get("/recovery/tunnel")

    assert_received {_, :upgrade, {:websocket, {Tunnel, %{address: address}, _}}}
    assert address == Gateway.address_key({203, 0, 113, 7})
  end

  defp start_gateway do
    put_gateway_config(host: "gw.example")
    start_supervised!(Gateway)
  end

  # The upgrade check reads the host header, which a test conn leaves out
  defp upgrade_request(conn) do
    %{conn | req_headers: [{"host", "gw.example"} | conn.req_headers]}
    |> put_req_header("upgrade", "websocket")
    |> put_req_header("connection", "upgrade")
    |> put_req_header("sec-websocket-key", Base.encode64(:crypto.strong_rand_bytes(16)))
    |> put_req_header("sec-websocket-version", "13")
  end
end
