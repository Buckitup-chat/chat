defmodule ChatWeb.Recovery.TunnelControllerTest do
  @moduledoc "Not async: the gateway is one per VM."

  use ChatWeb.ConnCase, async: false

  import Chat.Test.RecoveryGatewayFixtures, only: [put_gateway_config: 1]

  alias Chat.Recovery.Gateway

  test "answers 404 while no gateway runs here", %{conn: conn} do
    assert json_response(get(conn, "/recovery/tunnel"), 404) == %{"error" => "not_found"}
  end

  test "upgrades a WebSocket request while the gateway runs", %{conn: conn} do
    put_gateway_config(host: "gw.example")
    start_supervised!(Gateway)

    # The upgrade check reads the host header, which a test conn leaves out
    conn =
      %{conn | req_headers: [{"host", "gw.example"} | conn.req_headers]}
      |> put_req_header("upgrade", "websocket")
      |> put_req_header("connection", "upgrade")
      |> put_req_header("sec-websocket-key", Base.encode64(:crypto.strong_rand_bytes(16)))
      |> put_req_header("sec-websocket-version", "13")
      |> get("/recovery/tunnel")

    assert conn.state == :upgraded
  end
end
