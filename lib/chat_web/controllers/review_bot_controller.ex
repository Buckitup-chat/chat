defmodule ChatWeb.ReviewBotController do
  @moduledoc """
  POST /r/api/bot/start: an origin starts its review bot on this server with the
  bot's identity (`Identity.encode/1`, base64) and bearer token, signed by the origin.
  """

  use ChatWeb, :controller

  alias Chat.ReviewBot.Identity
  alias Chat.ReviewBot.Runner
  alias ChatWeb.RateLimiter
  alias ChatWeb.Utils.IngestPop

  @start_errors %{
    bot_not_found: {:not_found, "Bot not found"},
    bot_deleted: {:gone, "Bot has been deleted"},
    invalid_identity: {:unprocessable_entity, "Invalid bot identity"},
    identity_mismatch: {:unprocessable_entity, "Identity does not match bot_hash"},
    invalid_pop: {:unauthorized, "Invalid proof of possession"},
    invalid_auth_token: {:bad_request, "auth_token must be a string"}
  }

  def start(conn, %{"bot_hash" => bot_hash, "identity_b64" => identity_b64} = params)
      when is_binary(bot_hash) and is_binary(identity_b64) do
    with {:ok, auth_token} <- fetch_auth_token(params),
         {:ok, bot} <- Runner.fetch_live_bot(bot_hash),
         :ok <- check_rate_limit(bot.origin_hash),
         {:ok, pop_context} <- IngestPop.context(params),
         {:ok, identity} <- decode_identity(identity_b64),
         {:ok, status} <- Runner.start_by_origin(bot, identity, auth_token, pop_context) do
      json(conn, %{bot_hash: bot_hash, status: status})
    else
      {:error, {:rate_limited, retry_after}} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(retry_after))
        |> put_status(:too_many_requests)
        |> json(%{error: "Too many requests"})

      {:error, {:unauthorized, msg}} ->
        conn |> put_status(:unauthorized) |> json(%{error: msg})

      {:error, reason} ->
        {status, msg} = Map.get(@start_errors, reason, {:unprocessable_entity, inspect(reason)})
        conn |> put_status(status) |> json(%{error: msg})
    end
  end

  def start(conn, _params) do
    conn |> put_status(:bad_request) |> json(%{error: "bot_hash and identity_b64 are required"})
  end

  defp check_rate_limit(origin_hash) do
    case RateLimiter.check({:bot_start, origin_hash}) do
      :ok -> :ok
      {:error, retry_after} -> {:error, {:rate_limited, retry_after}}
    end
  end

  defp fetch_auth_token(params) do
    case params["auth_token"] do
      token when is_binary(token) or is_nil(token) -> {:ok, token}
      _ -> {:error, :invalid_auth_token}
    end
  end

  defp decode_identity(identity_b64) do
    with {:ok, json} <- Base.decode64(identity_b64, padding: false),
         {:ok, identity} <- Identity.decode(json) do
      {:ok, identity}
    else
      _ -> {:error, :invalid_identity}
    end
  end
end
