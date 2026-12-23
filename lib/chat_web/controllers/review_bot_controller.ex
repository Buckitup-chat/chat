defmodule ChatWeb.ReviewBotController do
  @moduledoc """
  POST /r/api/bot/start: an origin starts its review bot on this server with the
  bot's identity and bearer token sealed for the server's PQ identity
  (`Identity.seal_for_server/3`, key from `GET /electric/v1/device_identity`),
  signed by the origin. Nothing secret travels in the clear.
  """

  use ChatWeb, :controller
  use Toolbox.OriginLog

  alias Chat.Data.Types.UserHash
  alias Chat.ReviewBot.Runner
  alias ChatWeb.Utils.ClientIp
  alias ChatWeb.Utils.IngestPop
  alias ChatWeb.Utils.RateLimited

  @start_errors %{
    bot_not_found: {:not_found, "Bot not found"},
    bot_deleted: {:gone, "Bot has been deleted"},
    invalid_identity: {:unprocessable_entity, "Invalid bot identity"},
    identity_mismatch: {:unprocessable_entity, "Identity does not match bot_hash"},
    invalid_pop: {:unauthorized, "Invalid proof of possession"},
    invalid_params: {:bad_request, "Malformed bot_hash or sealed identity"}
  }

  def start(conn, %{"bot_hash" => _, "secret_b64" => _, "encrypted_identity_b64" => _} = params) do
    with :ok <- RateLimited.check({:bot_start_ip, ClientIp.of(conn)}),
         {:ok, bot_hash} <- cast_bot_hash(params["bot_hash"]),
         {:ok, sealed} <- decode_sealed(params),
         {:ok, bot} <- Runner.fetch_live_bot(bot_hash),
         {:ok, pop_context} <- IngestPop.context(params),
         {:ok, status} <- Runner.start_by_origin(bot, sealed, pop_context) do
      json(conn, %{bot_hash: bot_hash, status: status})
    else
      {:error, {:rate_limited, retry_after}} ->
        RateLimited.too_many_requests(conn, retry_after)

      {:error, {:unauthorized, msg}} ->
        conn |> put_status(:unauthorized) |> json(%{error: msg})

      {:error, reason} ->
        {status, msg} = Map.get_lazy(@start_errors, reason, fn -> unexpected(reason) end)
        conn |> put_status(status) |> json(%{error: msg})
    end
  end

  def start(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "bot_hash, secret_b64 and encrypted_identity_b64 are required"})
  end

  defp cast_bot_hash(bot_hash) do
    case UserHash.cast(bot_hash) do
      {:ok, _} -> {:ok, bot_hash}
      :error -> {:error, :invalid_params}
    end
  end

  # The auth token is optional: both of its fields or neither
  defp decode_sealed(params) do
    with {:ok, secret} <- decode_b64(params["secret_b64"]),
         {:ok, encrypted} <- decode_b64(params["encrypted_identity_b64"]),
         {:ok, token_secret} <- decode_optional_b64(params["auth_token_secret_b64"]),
         {:ok, encrypted_token} <- decode_optional_b64(params["encrypted_auth_token_b64"]),
         {:token_pair, true} <- {:token_pair, is_nil(token_secret) == is_nil(encrypted_token)} do
      {:ok,
       %{
         secret: secret,
         encrypted_identity: encrypted,
         auth_token_secret: token_secret,
         encrypted_auth_token: encrypted_token
       }}
    else
      _ -> {:error, :invalid_params}
    end
  end

  defp decode_optional_b64(nil), do: {:ok, nil}
  defp decode_optional_b64(value), do: decode_b64(value)

  defp decode_b64(value) when is_binary(value), do: Base.decode64(value, padding: false)
  defp decode_b64(_), do: :error

  # Internal terms stay in the log, not in the response
  defp unexpected(reason) do
    log("Review bot start failed: #{inspect(reason)}", :warning)
    {:unprocessable_entity, "Cannot start the bot"}
  end
end
