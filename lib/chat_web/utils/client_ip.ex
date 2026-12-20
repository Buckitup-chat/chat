defmodule ChatWeb.Utils.ClientIp do
  @moduledoc """
  The client's address for per-client limits. Behind a reverse proxy on a
  local or private address, every client arrives from the proxy: the client
  is then the last `X-Forwarded-For` entry, the one the proxy appended.
  From anywhere else the header is the client's own word and is ignored.
  """

  import Plug.Conn, only: [get_req_header: 2]
  import Bitwise

  def of(conn) do
    with true <- proxy?(conn.remote_ip),
         [_ | _] = headers <- get_req_header(conn, "x-forwarded-for"),
         last = headers |> List.last() |> String.split(",") |> List.last() |> String.trim(),
         {:ok, ip} <- :inet.parse_strict_address(String.to_charlist(last)) do
      ip
    else
      _ -> conn.remote_ip
    end
  end

  defp proxy?({127, _, _, _}), do: true
  defp proxy?({10, _, _, _}), do: true
  defp proxy?({172, b, _, _}) when b in 16..31, do: true
  defp proxy?({192, 168, _, _}), do: true
  defp proxy?({0, 0, 0, 0, 0, 0, 0, 1}), do: true

  defp proxy?({0, 0, 0, 0, 0, 0xFFFF, ab, cd}),
    do: proxy?({ab >>> 8, ab &&& 0xFF, cd >>> 8, cd &&& 0xFF})

  defp proxy?({a, _, _, _, _, _, _, _}) when (a &&& 0xFE00) == 0xFC00, do: true
  defp proxy?(_), do: false
end
