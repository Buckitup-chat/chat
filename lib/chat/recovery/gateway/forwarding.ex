defmodule Chat.Recovery.Gateway.Forwarding do
  @moduledoc """
  A client's request for a node, sent through the node's tunnel and answered
  by the device (`pq_recovery_node_gateway` § Forwarding).

  Only the node's public routes cross: `GET /health`, `GET /info`,
  `POST /shares`, `GET /shares/:id` and `POST /shares/:id/release`. The
  device's other routes, its chat and its LAN stay out of reach.
  """

  alias Chat.Recovery.Gateway.Tunnels

  @type request :: %{method: String.t(), path: String.t(), query: String.t(), body: map()}

  @doc "Whether `method` and the path `segments` name a node route the gateway forwards"
  @spec node_route?(String.t(), [String.t()]) :: boolean()
  def node_route?(method, segments) do
    case {method, segments} do
      {"GET", ["health"]} -> true
      {"GET", ["info"]} -> true
      {"POST", ["shares"]} -> true
      {"GET", ["shares", id]} -> plain_segment?(id)
      {"POST", ["shares", id, "release"]} -> plain_segment?(id)
      _ -> false
    end
  end

  @doc """
  The path of the decoded `segments`, each encoded again: the device gets the
  route the gateway checked

      iex> Chat.Recovery.Gateway.Forwarding.path(["shares", "a/../b?c"])
      "/shares/a%2F..%2Fb%3Fc"
  """
  @spec path([String.t()]) :: String.t()
  def path(segments),
    do: "/" <> Enum.map_join(segments, "/", &URI.encode(&1, fn c -> URI.char_unreserved?(c) end))

  @doc """
  Sends `request` to the tunnel of `node_id` and waits up to `timeout` for the
  device's status and body. `{:error, :no_tunnel}` when no tunnel of the node
  is open here, or it closes before answering.
  """
  @spec request(String.t(), request(), timeout()) ::
          {:ok, 100..599, term()} | {:error, :no_tunnel | :timeout}
  def request(node_id, request, timeout) do
    case Tunnels.lookup(node_id) do
      nil -> {:error, :no_tunnel}
      socket -> await(socket, request, timeout)
    end
  end

  # The router decoded the segments: `%2F..` in an id would name another route
  defp plain_segment?(id), do: id =~ ~r/\A[0-9A-Za-z_-]+\z/

  # The monitor is also the alias the answer comes to: once it is gone, a late
  # answer is dropped instead of reaching the next request of this process
  defp await(socket, request, timeout) do
    ref = Process.monitor(socket, alias: :demonitor)
    send(socket, {:forward, ref, request, timeout})

    receive do
      {^ref, status, body} ->
        Process.demonitor(ref, [:flush])
        {:ok, status, body}

      {:DOWN, ^ref, :process, _socket, _reason} ->
        {:error, :no_tunnel}
    after
      timeout ->
        Process.demonitor(ref, [:flush])
        {:error, :timeout}
    end
  end
end
