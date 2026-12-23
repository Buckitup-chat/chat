defmodule Chat.ReviewBot.Runner do
  @moduledoc """
  Starts and stops bot `Worker`s: with the origin's key (sandbox pages) or with
  the bot's identity its origin sealed for this server (`POST /r/api/bot/start`).

  A started bot's identity and auth token are kept in `AdminDb` (node-local, never
  synced) sealed for the server's PQ identity (`Identity.seal_for_server/3`), and
  `reconcile/0` (run by `Restorer`) starts it again after a crash or a restart.
  Plain keys exist only inside the running `Worker`.
  """

  use Toolbox.OriginLog

  alias Chat.AdminDb
  alias Chat.Data.OriginBot
  alias Chat.Pq.ServerIdentity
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
  Starts `bot` with the identity and auth token its origin sealed for this server
  (`sealed`), once the origin proves its key with `pop_context`. The stored auth
  token is encrypted to the origin, so the server takes the one given: the origin's
  PoP is what authorizes. Running already is ok; another token restarts the bot.
  Calls for one bot run one at a time.
  """
  def start_by_origin(bot, sealed, pop_context) do
    with :ok <- verify_origin_pop(bot.origin_hash, pop_context),
         {:ok, identity, auth_token} <- open(sealed),
         :ok <- verify_identity(bot.bot_hash, identity) do
      serialized(bot.bot_hash, fn -> start_or_restart(bot, sealed, auth_token) end)
    end
  end

  defp start_or_restart(bot, sealed, auth_token) do
    cond do
      not Worker.running?(bot.bot_hash) ->
        with {:ok, _pid} <- start(bot, sealed), do: {:ok, :started}

      same_token?(bot.bot_hash, auth_token) ->
        {:ok, :already_running}

      true ->
        stop(bot.bot_hash)
        with {:ok, _pid} <- start(bot, sealed), do: {:ok, :restarted}
    end
  end

  # A Worker without a token answers any bearer with `:no_auth_token_configured`
  defp same_token?(bot_hash, auth_token) do
    expected = if auth_token, do: :ok, else: {:error, :no_auth_token_configured}
    verify_auth_if_running(bot_hash, auth_token || "") == expected
  end

  # One that stops meanwhile holds no token at all
  defp verify_auth_if_running(bot_hash, bearer) do
    Worker.verify_auth(bot_hash, bearer)
  catch
    :exit, _ -> {:error, :not_running}
  end

  @doc "Decrypts the bot's identity and auth token with the origin's `crypt_skey`, then starts it."
  def decrypt_and_start(bot, origin_crypt_skey) do
    with {:ok, identity} <-
           Identity.unwrap(bot.secret_b64, bot.encrypted_identity_b64, origin_crypt_skey),
         {:ok, auth_token} <-
           Identity.unwrap_token(bot.secret_b64, bot.encrypted_auth_token_b64, origin_crypt_skey) do
      sealed = Identity.seal_for_server(identity, auth_token, ServerIdentity.get().crypt_pkey)
      serialized(bot.bot_hash, fn -> start(bot, sealed) end)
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
  Starts every kept bot that is not running and whose `origin_bots` row is live,
  drops the keys of soft-deleted ones; a row not here yet keeps its keys and is
  tried again next time. One bot failing does not stop the others.
  Returns the counts per outcome.
  """
  def reconcile do
    @kept_from
    |> AdminDb.values(@kept_to)
    |> Enum.map(&reconcile_kept/1)
    |> Enum.frequencies()
  end

  defp reconcile_kept(%{bot_hash: bot_hash} = kept) do
    if Worker.running?(bot_hash), do: :running, else: restore_isolated(kept)
  end

  # A raising query or a stuck call fails this bot only
  defp restore_isolated(kept) do
    restore_kept(kept)
  rescue
    error ->
      log("Review bot restore failed: #{inspect(error.__struct__)}", :warning)
      :failed
  catch
    :exit, _ -> :failed
  end

  defp restore_kept(%{bot_hash: bot_hash, sealed: sealed}) do
    case fetch_live_bot(bot_hash) do
      {:ok, bot} ->
        serialized(bot_hash, fn -> start_kept(bot, sealed) end)

      {:error, :bot_deleted} ->
        forget(bot_hash)
        :dropped

      {:error, :bot_not_found} ->
        :missing
    end
  end

  # Kept still (not stopped meanwhile) and not started by a concurrent call
  defp start_kept(bot, sealed) do
    with {:kept, true} <- {:kept, AdminDb.get(kept_key(bot.bot_hash)) != nil},
         {:running, false} <- {:running, Worker.running?(bot.bot_hash)},
         {:ok, _pid} <- start_worker(bot, sealed) do
      :started
    else
      {:kept, false} -> :dropped
      {:running, true} -> :running
      _ -> :failed
    end
  end

  defp start(bot, sealed) do
    with {:ok, _pid} = started <- start_worker(bot, sealed) do
      AdminDb.put(kept_key(bot.bot_hash), %{bot_hash: bot.bot_hash, sealed: sealed})
      started
    end
  end

  defp start_worker(bot, sealed) do
    init_arg = %{bot_hash: bot.bot_hash, origin_hash: bot.origin_hash, sealed: sealed}
    DynamicSupervisor.start_child(@supervisor, {Worker, init_arg})
  end

  defp open(sealed), do: Identity.open_sealed(sealed, ServerIdentity.get().crypt_skey)

  defp serialized(bot_hash, fun), do: :global.trans({{__MODULE__, bot_hash}, self()}, fun)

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
