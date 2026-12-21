defmodule Chat.Recovery.Notifications.TelegramLinks do
  @moduledoc """
  One-time Telegram deep links: two consents, each from the party it binds
  (`backitup-recovery-backend` `528a73e`). The app signs for the wallet and
  buys a link `https://t.me/<bot>?start=<code>`; the chat that opens it and
  presses Start is subscribed for that wallet.

  A code is good for one chat, once, for ten minutes. One signed text
  buys one code (keyed by wallet and `ts`, so a re-spelled signature buys
  nothing), and a wallet holds at most 3 unused.
  """

  import Ecto.Query, only: [from: 2]

  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.TelegramLink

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
    repo = Notifications.repo()
    wallet = String.downcase(wallet)
    now |> expired() |> repo.delete_all()

    with {:unused, unused} when unused < @max_unused <- {:unused, unused(repo, wallet)},
         {:full, false} <- {:full, full?(wallet)},
         code = new_code(),
         {:ok, _} <- insert(repo, code, wallet, proof_ts, now + @ttl) do
      {:ok,
       %{
         url: "https://t.me/#{bot_username}?start=#{code}",
         expiresAt: (now + @ttl) |> DateTime.from_unix!() |> DateTime.to_iso8601()
       }}
    else
      {:unused, _} -> {:error, {:conflict, "a wallet holds at most #{@max_unused} unused links"}}
      {:full, true} -> {:error, {:conflict, full_message()}}
      {:error, _} -> {:error, {:conflict, "this proof was already used"}}
    end
  end

  defp expired(now), do: from(l in TelegramLink, where: l.expires_at <= ^now)

  defp unused(repo, wallet) do
    query = from(l in TelegramLink, where: l.wallet == ^wallet and is_nil(l.redeemed_at))
    repo.aggregate(query, :count)
  end

  defp full?(wallet), do: length(Notifications.list(wallet)) >= Notifications.max_per_wallet()

  defp full_message,
    do: "a wallet holds at most #{Notifications.max_per_wallet()} subscriptions; delete one first"

  # 24 random bytes: Telegram takes up to 64 characters of [A-Za-z0-9_-]
  defp new_code, do: 24 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  defp insert(repo, code, wallet, proof_ts, expires_at) do
    %TelegramLink{code: code, wallet: wallet, proof_ts: proof_ts, expires_at: expires_at}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:wallet, :proof_ts],
      name: :recovery_telegram_links_proof_idx
    )
    |> repo.insert()
  end

  @doc """
  Redeems `code` for `chat_id` and subscribes that chat for the code's wallet:
  `{:ok, wallet}`, or the reason it did not. A refused chat leaves the code
  unspent: it works once the wallet has room.
  """
  @spec redeem(String.t(), String.t(), integer()) ::
          {:ok, String.t()} | {:error, :unknown_code | Notifications.refusal()}
  def redeem(code, chat_id, now) do
    unused =
      from(l in TelegramLink,
        where: l.code == ^code and is_nil(l.redeemed_at) and l.expires_at > ^now,
        select: l.wallet
      )

    repo = Notifications.repo()

    repo.transaction(fn ->
      with {1, [wallet]} <- repo.update_all(unused, set: [redeemed_at: now]),
           {:ok, _id} <- Notifications.subscribe_chat(wallet, chat_id) do
        wallet
      else
        {0, _} -> repo.rollback(:unknown_code)
        {:error, refusal} -> repo.rollback(refusal)
      end
    end)
  end
end
