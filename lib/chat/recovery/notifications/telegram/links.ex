defmodule Chat.Recovery.Notifications.Telegram.Links do
  @moduledoc """
  One-time Telegram deep links (`Telegram.Link`): two consents, each from the
  party it binds. The app signs for the wallet and buys a link
  `https://t.me/<bot>?start=<code>`; the chat that opens it and presses Start
  (`Telegram.Bot`) is subscribed for that wallet.

  A code is good for one chat, once, for ten minutes. One signed text buys one
  code (keyed by wallet and `ts`), and a wallet holds at most 3 unused
  (`pq_recovery_services` § Subscribing and sending).
  """

  import Ecto.Query, only: [from: 2]

  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.Telegram.Link

  @ttl 600
  @max_unused 3

  @doc """
  Buys a code for `wallet` with the proof of `proof_ts`, for the bot named
  `bot_username`: `{:ok, %{url: …, expiresAt: …}}`, `expiresAt` in ISO 8601
  as the TypeScript backend answers it.
  """
  @spec buy(String.t(), integer(), String.t(), integer()) ::
          {:ok, %{url: String.t(), expiresAt: String.t()}} | {:error, Notifications.refusal()}
  def buy(wallet, proof_ts, bot_username, now) do
    wallet = Notifications.normalize_wallet(wallet)
    delete_expired(now)

    with {:unused, unused} when unused < @max_unused <- {:unused, count_unused(wallet)},
         {:full, false} <- {:full, Notifications.full?(wallet)},
         code = new_code(),
         {:ok, _} <- insert(code, wallet, proof_ts, now + @ttl) do
      {:ok,
       %{
         url: "https://t.me/#{bot_username}?start=#{code}",
         expiresAt: (now + @ttl) |> DateTime.from_unix!() |> DateTime.to_iso8601()
       }}
    else
      {:unused, _} -> {:error, {:conflict, "a wallet holds at most #{@max_unused} unused links"}}
      {:full, true} -> {:error, Notifications.full_refusal()}
      {:error, _} -> {:error, {:conflict, "this proof was already used"}}
    end
  end

  defp delete_expired(now) do
    query = from(l in Link, where: l.expires_at <= ^now)
    Notifications.repo().delete_all(query)
  end

  defp count_unused(wallet) do
    query = from(l in Link, where: l.wallet == ^wallet and is_nil(l.redeemed_at))
    Notifications.repo().aggregate(query, :count)
  end

  # 24 random bytes: Telegram takes up to 64 characters of [A-Za-z0-9_-]
  defp new_code, do: 24 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  defp insert(code, wallet, proof_ts, expires_at) do
    %Link{code: code, wallet: wallet, proof_ts: proof_ts, expires_at: expires_at}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:wallet, :proof_ts],
      name: :recovery_telegram_links_proof_idx
    )
    |> Notifications.repo().insert()
  end

  @doc """
  Redeems `code` for `chat_id` and subscribes that chat for the code's wallet:
  `{:ok, wallet}`, or the reason it did not. A refused chat leaves the code
  unspent: it works once the wallet has room.
  """
  @spec redeem(String.t(), String.t(), integer()) ::
          {:ok, String.t()} | {:error, :unknown_code | Notifications.refusal()}
  def redeem(code, chat_id, now) do
    repo = Notifications.repo()

    repo.transaction(fn ->
      with {1, [wallet]} <- spend(code, now),
           {:ok, _id} <- Notifications.subscribe_chat(wallet, chat_id) do
        wallet
      else
        {0, _} -> repo.rollback(:unknown_code)
        {:error, refusal} -> repo.rollback(refusal)
      end
    end)
  end

  defp spend(code, now) do
    query =
      from(l in Link,
        where: l.code == ^code and is_nil(l.redeemed_at) and l.expires_at > ^now,
        select: l.wallet
      )

    Notifications.repo().update_all(query, set: [redeemed_at: now])
  end
end
