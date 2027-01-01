defmodule ChatWeb.TurnCredentialsController do
  use ChatWeb, :controller

  alias Chat.Pq.ReadGate
  alias Chat.Turn.Config
  alias Chat.Turn.Credentials
  alias Chat.Turn.LanRelay
  alias Chat.Turn.RateLimiter
  alias ChatWeb.Utils.ClientIp

  def create(conn, params) do
    case relay_uris(conn) do
      {:ok, uris} ->
        issue_credentials(conn, params, uris)

      :unavailable ->
        conn
        |> put_status(503)
        |> json(%{error: "turn_unavailable"})
    end
  end

  def options(conn, _params), do: send_resp(conn, 204, "")

  defp relay_uris(conn) do
    case Config.mode() do
      :server ->
        if Config.enabled?(), do: {:ok, Config.uris()}, else: :unavailable

      :lan ->
        %{address: local_ip} = get_sock_data(conn)
        if LanRelay.active?(local_ip), do: {:ok, [Config.lan_uri(local_ip)]}, else: :unavailable
    end
  end

  # The limit is counted only after PoP passes, so junk requests from a shared
  # address can't exhaust the bucket of a client that authenticates correctly.
  defp issue_credentials(conn, params, uris) do
    with {:ok, _sign_pkey} <-
           ReadGate.verify_user(params["user_hash"], params["challenge_id"], params["signature"]),
         :ok <- RateLimiter.check_and_increment(ClientIp.of(conn)) do
      {username, credential, ttl} = Credentials.issue()
      json(conn, %{username: username, credential: credential, ttl: ttl, uris: uris})
    else
      {:error, retry_after} when is_integer(retry_after) ->
        conn
        |> put_status(429)
        |> json(%{error: "rate_limited", retry_after: retry_after})

      {:error, reason} ->
        reject(conn, reason)
    end
  end

  defp reject(conn, reason) do
    {status, body} =
      case reason do
        :invalid_challenge ->
          {401, %{error: "Invalid or expired challenge"}}

        :unknown_user ->
          {401, %{error: "unknown_user"}}

        :invalid_signature ->
          {401, %{error: "invalid_signature"}}
      end

    conn
    |> put_status(status)
    |> json(body)
  end
end
