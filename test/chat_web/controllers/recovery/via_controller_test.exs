defmodule ChatWeb.Recovery.ViaControllerTest do
  @moduledoc "Not async: the gateway is one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryGatewayFixtures
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0]
  import Chat.Test.RecoveryReadApiFixtures, only: [configure_chain: 1]
  import Chat.Test.RecoveryTunnelDevice
  import Support.LogHelper

  alias Chat.Recovery.Gateway

  test "answers 404 when this server is no gateway", %{conn: conn} do
    configure_chain(%{gateway: :off})
    path = "/recovery/via/#{node_key().id}/health"

    assert %{"error" => "not_found"} == conn |> get(path) |> json_response(404)
  end

  test "answers 503 for node routes only while the gateway is enabled but not running",
       %{conn: conn} do
    configure_chain(%{gateway: :open})
    via = "/recovery/via/#{node_key().id}"

    holding = get(conn, via <> "/shares/0x01")
    assert %{"error" => "gateway_down"} == json_response(holding, 503)
    assert ["*"] == get_resp_header(holding, "access-control-allow-origin")

    for path <- [via <> "/chat", "/recovery/via/n_00/health"] do
      assert %{"error" => "not_found"} == conn |> get(path) |> json_response(404)
    end
  end

  describe "with the gateway running" do
    setup do
      put_gateway_config(host: gateway_host(), answer_timeout: 100, max_body: 1024)
      %{key: node_key(), operator: create_account()}
    end

    test "forwards the method, path, query and body, no header, and answers the device's",
         %{conn: conn} = ctx do
      start_supervised!(Gateway)
      start_device(ctx.key, ctx.operator, &echo/1)

      response =
        conn
        |> put_req_header("origin", "https://wallet.example")
        |> put_req_header("authorization", "Bearer secret")
        |> post("/recovery/via/#{ctx.key.id}/shares?v=3", %{"id" => "0x01"})

      assert %{"held" => true} == json_response(response, 201)
      assert ["*"] == get_resp_header(response, "access-control-allow-origin")

      assert_receive {:frame, frame}
      assert %{"method" => "POST", "path" => "/shares", "query" => "v=3"} = frame
      assert %{"id" => "0x01"} = frame["body"]
      assert frame |> Map.keys() |> Enum.sort() == ~W(body method path query req_id)
    end

    test "answers 404 for any path but the node's public routes", %{conn: conn} = ctx do
      start_supervised!(Gateway)
      start_device(ctx.key, ctx.operator, &echo/1)
      via = "/recovery/via/#{ctx.key.id}"

      for response <- [
            get(conn, via <> "/endorsement/draft"),
            post(conn, via <> "/endorsement", %{}),
            get(conn, via <> "/chat"),
            post(conn, via <> "/health", %{}),
            get(conn, via <> "/shares/0x01/release"),
            put(conn, via <> "/shares", %{})
          ] do
        assert %{"error" => "not_found"} == json_response(response, 404)
      end

      refute_received {:frame, _}
    end

    test "an encoded slash in an id does not reach another route", %{conn: conn} = ctx do
      start_supervised!(Gateway)
      start_device(ctx.key, ctx.operator, &echo/1)
      path = "/recovery/via/#{ctx.key.id}/shares/x%2F..%2F..%2Fendorsement%2Fdraft"

      assert %{"error" => "not_found"} == conn |> get(path) |> json_response(404)
      refute_received {:frame, _}
    end

    test "answers 404 and logs nothing for a node id of another form", %{conn: conn} do
      start_supervised!(Gateway)

      log =
        with_debug_log(fn ->
          assert %{"error" => "not_found"} ==
                   conn
                   |> get("/recovery/via/x%0A%5Binfo%5D%20forged/health")
                   |> json_response(404)
        end)

      refute log =~ "Recovery gateway"
    end

    test "answers 503 with no tunnel of the node here", %{conn: conn} = ctx do
      start_supervised!(Gateway)

      assert %{"error" => "no_tunnel"} ==
               conn |> get("/recovery/via/#{ctx.key.id}/health") |> json_response(503)
    end

    test "answers 504 when the device does not answer in time", %{conn: conn} = ctx do
      start_supervised!(Gateway)
      start_device(ctx.key, ctx.operator, fn _frame -> :silent end)

      assert %{"error" => "timeout"} ==
               conn |> get("/recovery/via/#{ctx.key.id}/info") |> json_response(504)
    end

    test "answers 413 for a body over the limit, without forwarding it", %{conn: conn} = ctx do
      start_supervised!(Gateway)
      start_device(ctx.key, ctx.operator, &echo/1)
      body = %{"share_ecies" => String.duplicate("ab", 1024)}

      assert %{"error" => "too_large"} ==
               conn |> post("/recovery/via/#{ctx.key.id}/shares", body) |> json_response(413)

      refute_received {:frame, _}
    end

    test "answers 429 over the requests per node, with retry-after", %{conn: conn} = ctx do
      start_supervised!({Gateway, max_requests_per_node: 2})
      start_device(ctx.key, ctx.operator, &echo/1)
      health = "/recovery/via/#{ctx.key.id}/health"

      for _ <- 1..2, do: assert(conn |> get(health) |> json_response(201))

      response = get(conn, health)
      assert %{"error" => "rate_limited"} == json_response(response, 429)
      assert [seconds] = get_resp_header(response, "retry-after")
      assert String.to_integer(seconds) in 1..60
    end

    test "answers 429 over the requests per client address, any node", %{conn: conn} = ctx do
      start_supervised!({Gateway, max_requests_per_address: 2})
      other = node_key()
      start_device(ctx.key, ctx.operator, &echo/1)
      start_device(other, ctx.operator, &echo/1)

      assert conn |> get("/recovery/via/#{ctx.key.id}/health") |> json_response(201)
      assert conn |> get("/recovery/via/#{other.id}/health") |> json_response(201)

      assert %{"error" => "rate_limited"} ==
               conn |> get("/recovery/via/#{other.id}/info") |> json_response(429)
    end
  end

  defp echo(frame) do
    send(test_process(), {:frame, frame})
    {201, %{"held" => true}}
  end

  # The device runs in its own process: the test is its first caller
  defp test_process, do: Process.get(:"$callers") |> List.first()
end
