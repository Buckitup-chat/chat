defmodule ChatWeb.Recovery.ViaController do
  @moduledoc """
  `/recovery/via/:node_id/*path`: a client's request for a node behind NAT,
  forwarded through the node's tunnel as `/recovery/node/*path`
  (`pq_recovery_node_gateway` § Forwarding).

  Only the node's public routes cross (`Chat.Recovery.Gateway.Forwarding`),
  with the query and the body, never the headers. The gateway answers:

  | Status | When |
  |---|---|
  | `404` | not a node id, not a node route, or this server is no gateway |
  | `413` | a body over `Chat.Recovery.Gateway.max_body/0` |
  | `429` | over the requests per node or per client address, with `retry-after` |
  | `503` | no tunnel of the node is open here, or the gateway is enabled but not running |
  | `504` | the device does not answer within `Chat.Recovery.Gateway.answer_timeout/0` |

  and otherwise the device's status and body. Its log line holds the node, the
  client address and the status: metadata, never a body. Behind a trusted
  reverse proxy the client is the forwarded one (`ChatWeb.Utils.ClientIp`).
  """

  use ChatWeb, :controller

  require Logger

  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Gateway.Forwarding
  alias Chat.Recovery.Gateway.RateLimiter
  alias ChatWeb.Recovery.GatewayDownController
  alias ChatWeb.Recovery.NotFoundController
  alias ChatWeb.Utils.ClientIp
  alias Custodian.Id

  def forward(conn, %{"node_id" => node_id, "path" => segments} = params) do
    with {:node_route, true} <- {:node_route, node_route?(conn.method, node_id, segments)},
         {:running, true} <- {:running, Gateway.running?()} do
      request = %{
        method: conn.method,
        path: Forwarding.path(segments),
        query: conn.query_string,
        body: conn.body_params
      }

      conn
      |> answer(node_id, request)
      |> tap(&log(&1, node_id))
    else
      {:running, false} -> GatewayDownController.show(conn, params)
      {:node_route, false} -> NotFoundController.show(conn, params)
    end
  end

  defp node_route?(method, node_id, segments),
    do: Id.valid?(node_id) and Forwarding.node_route?(method, segments)

  defp answer(conn, node_id, request) do
    with {:body_size, true} <- {:body_size, body_size(conn, request.body) <= Gateway.max_body()},
         :ok <- RateLimiter.check_and_increment(node_id, Gateway.address_key(ClientIp.of(conn))),
         {:ok, status, body} <- Forwarding.request(node_id, request, Gateway.answer_timeout()) do
      reply(conn, status, body)
    else
      {:body_size, false} ->
        reply(conn, 413, %{error: "too_large"})

      {:error, :rate_limited, seconds} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(seconds))
        |> reply(429, %{error: "rate_limited"})

      {:error, :no_tunnel} ->
        reply(conn, 503, %{error: "no_tunnel"})

      {:error, :timeout} ->
        reply(conn, 504, %{error: "timeout"})
    end
  end

  # A chunked body declares no length: the parsed body is measured too
  defp body_size(conn, body) do
    declared =
      with [length] <- get_req_header(conn, "content-length"),
           {bytes, ""} <- Integer.parse(length) do
        bytes
      else
        _ -> 0
      end

    max(declared, body |> Jason.encode!() |> byte_size())
  end

  defp reply(conn, status, body) do
    conn
    |> put_status(status)
    |> json(body)
  end

  defp log(conn, node_id) do
    Logger.info(fn ->
      [
        ["Recovery gateway: ", conn.method, " ", node_id],
        [" from ", :inet.ntoa(ClientIp.of(conn)), " → ", Integer.to_string(conn.status)]
      ]
    end)
  end
end
