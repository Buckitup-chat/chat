defmodule ChatWeb.Utils.ClientIp do
  @moduledoc """
  The client's address for per-client limits. Behind a reverse proxy listed in
  `config :chat, :trusted_proxies` (addresses, `TRUSTED_PROXIES` at runtime),
  every client arrives from the proxy: the client is then the last
  `X-Forwarded-For` entry, the one the proxy appended. From anywhere else the
  header is the client's own word and is ignored. None are trusted by default:
  on a device or a LAN server every client is a private peer.
  """

  import Plug.Conn, only: [get_req_header: 2]
  import Bitwise

  def of(conn, trusted \\ trusted_proxies()),
    do: of_peer(conn.remote_ip, get_req_header(conn, "x-forwarded-for"), trusted)

  @doc """
  The same from the peer's address and its `X-Forwarded-For` header values, in
  order: for a socket, from its `connect_info`.
  """
  def of_peer(peer, forwarded, trusted \\ trusted_proxies()) do
    with true <- normalize(peer) in trusted,
         [_ | _] <- forwarded,
         last = forwarded |> List.last() |> String.split(",") |> List.last() |> String.trim(),
         {:ok, ip} <- :inet.parse_strict_address(String.to_charlist(last)) do
      normalize(ip)
    else
      _ -> normalize(peer)
    end
  end

  @doc "Parses proxy addresses (strings), skipping malformed ones."
  def parse(addresses) do
    for address <- addresses,
        {:ok, ip} <- [
          address |> String.trim() |> String.to_charlist() |> :inet.parse_strict_address()
        ],
        do: normalize(ip)
  end

  defp trusted_proxies, do: :chat |> Application.get_env(:trusted_proxies, []) |> parse()

  # An IPv4 peer seen on a dual-stack socket
  defp normalize({0, 0, 0, 0, 0, 0xFFFF, ab, cd}),
    do: {ab >>> 8, ab &&& 0xFF, cd >>> 8, cd &&& 0xFF}

  defp normalize(ip), do: ip
end
