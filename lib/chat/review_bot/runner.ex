defmodule Chat.ReviewBot.Runner do
  @moduledoc """
  Starts and stops bot `Worker`s: with the origin's key (sandbox pages) or with
  the bot's identity sent by its origin (`POST /r/api/bot/start`).
  """

  alias Chat.Data.OriginBot
  alias Chat.ReviewBot.BinderQueries
  alias Chat.ReviewBot.Identity
  alias Chat.ReviewBot.Worker

  @supervisor Chat.ReviewBot.WorkerSupervisor

  @doc "The bot's `origin_bots` row, unless missing or soft-deleted."
  def fetch_live_bot(bot_hash) do
    case OriginBot.get_origin_bot(bot_hash) do
      nil -> {:error, :bot_not_found}
      %{deleted_flag: true} -> {:error, :bot_deleted}
      bot -> {:ok, bot}
    end
  end

  @doc """
  Starts `bot` with `identity` sent by its origin, which proves its key with
  `pop_context`. The stored auth token is encrypted to the origin, so the server
  takes the one given: the origin's PoP is what authorizes. Running already is ok.
  """
  def start_by_origin(bot, identity, auth_token, pop_context) do
    with :ok <- verify_origin_pop(bot.origin_hash, pop_context),
         :ok <- verify_identity(bot.bot_hash, identity) do
      case start(bot, identity, auth_token) do
        {:ok, _pid} -> {:ok, :started}
        {:error, {:already_started, _pid}} -> {:ok, :already_running}
        error -> error
      end
    end
  end

  @doc "Decrypts the bot's identity and auth token with the origin's `crypt_skey`, then starts it."
  def decrypt_and_start(bot, origin_crypt_skey) do
    with {:ok, identity} <-
           Identity.unwrap(bot.secret_b64, bot.encrypted_identity_b64, origin_crypt_skey),
         {:ok, auth_token} <-
           Identity.unwrap_token(bot.secret_b64, bot.encrypted_auth_token_b64, origin_crypt_skey) do
      start(bot, identity, auth_token)
    end
  end

  def stop(bot_hash) do
    case Worker.whereis(bot_hash) do
      nil -> {:error, :not_running}
      pid -> DynamicSupervisor.terminate_child(@supervisor, pid)
    end
  end

  defp start(bot, identity, auth_token) do
    DynamicSupervisor.start_child(
      @supervisor,
      {Worker,
       %{
         bot_hash: bot.bot_hash,
         origin_hash: bot.origin_hash,
         identity: identity,
         auth_token: auth_token
       }}
    )
  end

  defp verify_origin_pop(origin_hash, %{challenge: challenge, signature: signature}) do
    with %{sign_pkey: sign_pkey} <- BinderQueries.get_card(origin_hash),
         true <- EnigmaPq.verify(challenge, signature, sign_pkey) do
      :ok
    else
      _ -> {:error, :invalid_pop}
    end
  end

  # The card's hash derives from its sign_pkey (`valid_card?`), the identity signs for it
  defp verify_identity(bot_hash, identity) do
    with card when card != nil <- BinderQueries.get_card(bot_hash),
         true <- BinderQueries.valid_card?(card),
         true <- signs_for?(identity, card) do
      :ok
    else
      _ -> {:error, :identity_mismatch}
    end
  end

  # A malformed key makes signing raise
  defp signs_for?(identity, card) do
    Identity.matches_card?(identity, card)
  rescue
    _ -> false
  end
end
