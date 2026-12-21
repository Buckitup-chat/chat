defmodule Chat.Recovery.Notifications.Webhook.Connection do
  @moduledoc """
  One HTTPS `POST` to an address already vetted, answered by its status alone.

  On `Mint` directly: the socket goes to the given address, while `Host`, SNI
  and the certificate check keep the URL's own host. (`Req` would start a
  connection pool for each host and never stop it, and wallets choose the
  hosts.) The connection closes at the status, so the answer's body is never
  read, however long. A redirect is not followed.
  """

  @doc """
  Posts `body` to `url` at `address`, all within `timeout` ms.
  `transport_opts` go to the socket (tests trust their own certificate).
  """
  @spec post(:inet.ip_address(), URI.t(), [{String.t(), String.t()}], iodata(), keyword()) ::
          {:ok, 100..599} | {:error, term()}
  def post(address, url, headers, body, opts) do
    timeout = Keyword.fetch!(opts, :timeout)
    deadline = now() + timeout

    transport_opts =
      opts
      |> Keyword.get(:transport_opts, [])
      |> Keyword.merge(timeout: timeout, inet6: tuple_size(address) == 8)

    with {:ok, conn} <-
           Mint.HTTP1.connect(:https, literal(address), url.port,
             hostname: url.host,
             mode: :passive,
             transport_opts: transport_opts
           ) do
      conn
      |> Mint.HTTP1.request("POST", target(url), headers, body)
      |> await_status(deadline)
    end
  end

  # Mint takes a tuple too, but its `hostname/2` spec does not
  defp literal(address), do: address |> :inet.ntoa() |> List.to_string()

  defp target(%URI{path: path, query: query}),
    do: URI.to_string(%URI{path: path || "/", query: query})

  defp await_status({:error, conn, reason}, _deadline), do: close(conn, {:error, reason})
  defp await_status({:ok, conn, ref}, deadline), do: receive_status(conn, ref, deadline)

  defp receive_status(conn, ref, deadline) do
    case Mint.HTTP1.recv(conn, 0, max(deadline - now(), 0)) do
      {:ok, conn, responses} ->
        case final_status(responses, ref) do
          nil -> receive_status(conn, ref, deadline)
          status -> close(conn, {:ok, status})
        end

      {:error, conn, reason, responses} ->
        case final_status(responses, ref) do
          nil -> close(conn, {:error, reason})
          status -> close(conn, {:ok, status})
        end
    end
  end

  # A `1xx` comes before the answer, it is not one
  defp final_status(responses, ref) do
    Enum.find_value(responses, fn
      {:status, ^ref, status} when status >= 200 -> status
      _ -> nil
    end)
  end

  defp close(conn, result) do
    {:ok, _conn} = Mint.HTTP1.close(conn)

    result
  end

  defp now, do: System.monotonic_time(:millisecond)
end
