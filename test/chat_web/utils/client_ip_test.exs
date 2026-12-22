defmodule ChatWeb.Utils.ClientIpTest do
  use ExUnit.Case, async: true
  import Plug.Test, only: [conn: 2]
  import Plug.Conn, only: [put_req_header: 3]

  alias ChatWeb.Utils.ClientIp

  @proxies ClientIp.parse(["172.18.0.2", "127.0.0.1", "::1"])

  defp from(peer, forwarded \\ nil) do
    conn = %{conn(:post, "/r/api/token/bind") | remote_ip: peer}
    if forwarded, do: put_req_header(conn, "x-forwarded-for", forwarded), else: conn
  end

  test "behind a trusted proxy, the entry the proxy appended" do
    assert ClientIp.of(from({172, 18, 0, 2}, "203.0.113.7"), @proxies) == {203, 0, 113, 7}

    assert ClientIp.of(from({127, 0, 0, 1}, "198.51.100.1, 203.0.113.7"), @proxies) ==
             {203, 0, 113, 7}

    assert ClientIp.of(from({0, 0, 0, 0, 0, 0, 0, 1}, "2001:db8::1"), @proxies) ==
             {8193, 3512, 0, 0, 0, 0, 0, 1}

    assert ClientIp.of(from({0, 0, 0, 0, 0, 0xFFFF, 0xAC12, 0x0002}, "203.0.113.7"), @proxies) ==
             {203, 0, 113, 7}
  end

  # On a device or LAN server every client is a private peer: its header is its own word
  test "a private peer that is not a trusted proxy is the client" do
    assert ClientIp.of(from({192, 168, 1, 20}, "203.0.113.7"), @proxies) == {192, 168, 1, 20}
    assert ClientIp.of(from({10, 0, 0, 5}, "203.0.113.8")) == {10, 0, 0, 5}
  end

  test "no proxy is trusted by default" do
    assert ClientIp.of(from({127, 0, 0, 1}, "203.0.113.7")) == {127, 0, 0, 1}
  end

  test "from a public address, the header is ignored" do
    assert ClientIp.of(from({198, 51, 100, 9}, "203.0.113.7"), @proxies) == {198, 51, 100, 9}
  end

  test "the peer when there is no usable header" do
    assert ClientIp.of(from({172, 18, 0, 2}), @proxies) == {172, 18, 0, 2}
    assert ClientIp.of(from({172, 18, 0, 2}, "not-an-address"), @proxies) == {172, 18, 0, 2}
  end

  test "from a socket's peer and its header values, the last value's last entry" do
    assert ClientIp.of_peer({127, 0, 0, 1}, ["198.51.100.1", "203.0.113.7"], @proxies) ==
             {203, 0, 113, 7}

    assert ClientIp.of_peer({192, 168, 1, 20}, ["203.0.113.7"], @proxies) == {192, 168, 1, 20}
    assert ClientIp.of_peer({127, 0, 0, 1}, [], @proxies) == {127, 0, 0, 1}
  end

  test "an IPv4 peer on a dual-stack socket comes out as IPv4, as a forwarded one does" do
    assert ClientIp.of_peer({0, 0, 0, 0, 0, 0xFFFF, 0x0102, 0x0304}, [], @proxies) == {1, 2, 3, 4}
  end

  test "malformed proxy addresses are skipped" do
    assert ClientIp.parse(["10.0.0.1", "nope", " 10.0.0.2 "]) == [{10, 0, 0, 1}, {10, 0, 0, 2}]
  end
end
