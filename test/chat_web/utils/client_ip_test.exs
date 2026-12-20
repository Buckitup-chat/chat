defmodule ChatWeb.Utils.ClientIpTest do
  use ExUnit.Case, async: true
  import Plug.Test, only: [conn: 2]
  import Plug.Conn, only: [put_req_header: 3]

  alias ChatWeb.Utils.ClientIp

  defp from(peer, forwarded \\ nil) do
    conn = %{conn(:post, "/r/api/token/bind") | remote_ip: peer}
    if forwarded, do: put_req_header(conn, "x-forwarded-for", forwarded), else: conn
  end

  test "behind a proxy on a private address, the entry the proxy appended" do
    assert ClientIp.of(from({172, 18, 0, 2}, "203.0.113.7")) == {203, 0, 113, 7}
    assert ClientIp.of(from({127, 0, 0, 1}, "198.51.100.1, 203.0.113.7")) == {203, 0, 113, 7}

    assert ClientIp.of(from({0, 0, 0, 0, 0, 0, 0, 1}, "2001:db8::1")) ==
             {8193, 3512, 0, 0, 0, 0, 0, 1}

    assert ClientIp.of(from({0, 0, 0, 0, 0, 0xFFFF, 0xAC12, 0x0002}, "203.0.113.7")) ==
             {203, 0, 113, 7}
  end

  test "from a public address, the header is ignored" do
    assert ClientIp.of(from({198, 51, 100, 9}, "203.0.113.7")) == {198, 51, 100, 9}
  end

  test "the peer when there is no usable header" do
    assert ClientIp.of(from({10, 0, 0, 5})) == {10, 0, 0, 5}
    assert ClientIp.of(from({10, 0, 0, 5}, "not-an-address")) == {10, 0, 0, 5}
  end
end
