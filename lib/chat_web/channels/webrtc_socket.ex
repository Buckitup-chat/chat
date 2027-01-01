defmodule ChatWeb.WebRTCSocket do
  @moduledoc """
  WebSocket handler for WebRTC peer connections.
  """
  use Phoenix.Socket

  alias ChatWeb.Utils.ClientIp

  # Channel definitions
  channel "room:*", ChatWeb.WebRTCChannel

  @impl true
  def connect(params, socket, connect_info) do
    peer_ip =
      case connect_info do
        %{peer_data: %{address: ip}} ->
          ip |> ClientIp.of_peer(forwarded(connect_info)) |> :inet.ntoa() |> to_string()

        _ ->
          "unknown"
      end

    {:ok, assign(socket, user_id: params["user_id"] || "anonymous", peer_ip: peer_ip)}
  end

  defp forwarded(connect_info),
    do: for({"x-forwarded-for", value} <- Map.get(connect_info, :x_headers, []), do: value)

  # Socket IDs are topics that allow you to identify all sockets for a given user:
  @impl true
  def id(socket), do: "webrtc_socket:#{socket.assigns.user_id}"
end
