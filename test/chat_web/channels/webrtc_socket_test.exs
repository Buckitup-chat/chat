defmodule ChatWeb.WebRTCSocketTest do
  # Sets :trusted_proxies in the application env
  use ChatWeb.ChannelCase, async: false

  import Chat.Test.TrustedProxies

  @forwarded [{"x-forwarded-for", "203.0.113.7"}]

  setup do: trust_proxies(["127.0.0.1"])

  defp peer_ip(connect_info) do
    {:ok, socket} = connect(ChatWeb.WebRTCSocket, %{}, connect_info: connect_info)
    socket.assigns.peer_ip
  end

  test "behind a trusted proxy, the client is the forwarded address" do
    assert peer_ip(%{peer_data: %{address: {127, 0, 0, 1}}, x_headers: @forwarded}) ==
             "203.0.113.7"
  end

  test "from a peer that is not a trusted proxy, the peer" do
    assert peer_ip(%{peer_data: %{address: {192, 168, 1, 20}}, x_headers: @forwarded}) ==
             "192.168.1.20"

    assert peer_ip(%{peer_data: %{address: {198, 51, 100, 9}}, x_headers: @forwarded}) ==
             "198.51.100.9"
  end

  test "the endpoint hands the socket its forwarded headers" do
    {_, _, opts} = List.keyfind(ChatWeb.Endpoint.__sockets__(), "/webrtc-socket", 0)
    assert :x_headers in get_in(opts, [:websocket, :connect_info])
  end
end
