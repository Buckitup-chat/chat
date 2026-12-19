defmodule Chat.ReviewBot.Runner do
  @moduledoc """
  Starts and stops bot `Worker`s: with the origin's key (sandbox pages) or with
  the bot's identity sent by its origin (`POST /r/api/bot/start`).

  A started bot's identity and auth token are kept in `AdminDb` (node-local, never
  synced), so `restore/0` starts it again after a server restart. Kept as is, like
  `:pq_server_identity`: the server holds a running bot's keys either way.
  """

  use Toolbox.OriginLog

  alias Chat.AdminDb
  alias Chat.Data.OriginBot
  alias Chat.ReviewBot.BinderQueries
  alias Chat.ReviewBot.Identity
  alias Chat.ReviewBot.Worker

  @supervisor Chat.ReviewBot.WorkerSupervisor
  # {:review_bot, hash} keys sort after {:review_bot, 0} and before {:"review_bot\0", 0}
  @kept_from {:review_bot, 0}
  @kept_to {:"review_bot\0", 0}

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
        {:error, {:already_started, _pid}} -> restart_on_new_token(bot, identity, auth_token)
        error -> error
      end
    end
  end

  # Running with another auth token: the origin rotated it
  defp restart_on_new_token(bot, identity, auth_token) do
    if same_token?(bot.bot_hash, auth_token) do
      {:ok, :already_running}
    else
      stop(bot.bot_hash)

      with {:ok, _pid} <- start(bot, identity, auth_token), do: {:ok, :restarted}
    end
  end

  # A Worker without a token answers any bearer with `:no_auth_token_configured`
  defp same_token?(bot_hash, nil),
    do: Worker.verify_auth(bot_hash, "") == {:error, :no_auth_token_configured}

  defp same_token?(bot_hash, auth_token), do: Worker.verify_auth(bot_hash, auth_token) == :ok

  @doc "Decrypts the bot's identity and auth token with the origin's `crypt_skey`, then starts it."
  def decrypt_and_start(bot, origin_crypt_skey) do
    with {:ok, identity} <-
           Identity.unwrap(bot.secret_b64, bot.encrypted_identity_b64, origin_crypt_skey),
         {:ok, auth_token} <-
           Identity.unwrap_token(bot.secret_b64, bot.encrypted_auth_token_b64, origin_crypt_skey) do
      start(bot, identity, auth_token)
    end
  end

  @doc "Stops the bot; it does not start again after a restart."
  def stop(bot_hash) do
    forget(bot_hash)

    case Worker.whereis(bot_hash) do
      nil -> {:error, :not_running}
      pid -> DynamicSupervisor.terminate_child(@supervisor, pid)
    end
  end

  @doc """
  `:ok` unless the bot's `origin_bots` row is soft-deleted: then the bot is stopped,
  its kept keys dropped, `{:error, :bot_deleted}`. Checked before the bot acts.
  """
  def ensure_live(bot_hash) do
    case fetch_live_bot(bot_hash) do
      {:error, :bot_deleted} = deleted ->
        stop(bot_hash)
        deleted

      _ ->
        :ok
    end
  end

  @doc "Drops the bot's kept keys: it does not start again after a restart."
  def forget(bot_hash), do: AdminDb.delete(kept_key(bot_hash))

  @doc """
  At boot: starts every kept bot whose `origin_bots` row is live, drops the keys of
  soft-deleted ones; a row not here yet keeps its keys. Logs counts only.
  """
  def restore do
    @kept_from
    |> AdminDb.values(@kept_to)
    |> Enum.map(&restore_kept/1)
    |> Enum.frequencies()
    |> then(&log("Review bots restored: #{inspect(&1)}", :info))
  end

  defp restore_kept(%{bot_hash: bot_hash} = kept) do
    with {:ok, bot} <- fetch_live_bot(bot_hash),
         {:ok, _pid} <- start_worker(%{kept | origin_hash: bot.origin_hash}) do
      :started
    else
      {:error, :bot_deleted} ->
        forget(bot_hash)
        :dropped

      {:error, :bot_not_found} ->
        :missing

      _ ->
        :failed
    end
  end

  defp start(bot, identity, auth_token) do
    init_arg = %{
      bot_hash: bot.bot_hash,
      origin_hash: bot.origin_hash,
      identity: identity,
      auth_token: auth_token
    }

    with {:ok, _pid} = started <- start_worker(init_arg) do
      AdminDb.put(kept_key(bot.bot_hash), init_arg)
      started
    end
  end

  defp start_worker(init_arg), do: DynamicSupervisor.start_child(@supervisor, {Worker, init_arg})

  defp kept_key(bot_hash), do: {:review_bot, bot_hash}

  defp verify_origin_pop(origin_hash, %{challenge: challenge, signature: signature}) do
    with %{sign_pkey: sign_pkey} = card <- BinderQueries.get_card(origin_hash),
         true <- BinderQueries.valid_card?(card),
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
