defmodule ChatWeb.Recovery.TunnelController do
  @moduledoc """
  `GET /recovery/tunnel`: a device's WebSocket upgrade into a gateway tunnel
  (`pq_recovery_node_gateway` § Registration). `ChatWeb.Recovery.GatewayDownController`
  answers while no gateway runs here.
  """

  use ChatWeb, :controller

  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Gateway.Tunnel
  alias ChatWeb.Recovery.GatewayDownController

  # A descriptor with an operator's PQ signature is under 8 KiB
  @max_frame_size 64 * 1024

  def connect(conn, params) do
    if Gateway.running?() do
      idle_timeout = Gateway.idle_timeout()

      state = %{
        address: Gateway.address_key(conn.remote_ip),
        host: Gateway.host(),
        policy: Gateway.policy(),
        idle_timeout: idle_timeout,
        registration_timeout: Gateway.registration_timeout()
      }

      # The tunnel closes a silent socket itself; the server's timeout is the backstop
      conn
      |> WebSockAdapter.upgrade(Tunnel, state,
        timeout: idle_timeout * 2,
        max_frame_size: @max_frame_size
      )
      |> halt()
    else
      GatewayDownController.show(conn, params)
    end
  end
end
