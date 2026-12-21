defmodule Chat.Recovery.Notifications do
  @moduledoc """
  External recovery notifications (`pq_recovery_services` § External channels):
  the subscriptions of this server. The caller has already proven the wallet
  (`Chat.Recovery.OwnerProof`).

  A subscription is held by the server where the owner made it, and only that
  server sends it (`Chat.Recovery.Notifications.Sender`). Subscriptions are not
  replicated, so another server never sees one and cannot send a duplicate. An
  owner who wants an alert to survive one server going down subscribes on two.
  They stay in the internal unit's Postgres (`repo/0`), whichever unit is the
  Default, as the node's store does: they are lost to no switch and go to no
  other drive.

  - A webhook is subscribed over HTTP, by the signature bound to its target.
  - A Telegram chat is subscribed only from that chat, by pressing Start on a
    one-time link the wallet bought (`Chat.Recovery.Notifications.TelegramLinks`):
    otherwise any wallet could point the bot at any chat.

  No answer ever carries a target, a chat id or a secret, except the webhook
  secret once, when it is made.
  """

  import Ecto.Query, only: [from: 2]

  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.Notifications.Webhook
  alias Chat.Storage.Unit

  @max_per_wallet 5
  @max_target 2048

  @type refusal :: {:bad_request | :conflict | :not_found | :unauthorized, String.t()}

  @doc "Where subscriptions, the sent-log and Telegram links are kept"
  @spec repo() :: module()
  def repo, do: Unit.internal() |> Unit.repo()

  @doc "At most this many subscriptions per wallet"
  def max_per_wallet, do: @max_per_wallet

  @doc """
  Subscribes `wallet` to a webhook at `target` and returns its id and HMAC
  secret, the only time the secret is shown. Telegram is refused here.
  """
  @spec subscribe(String.t(), String.t(), String.t()) ::
          {:ok, %{id: String.t(), kind: String.t(), secret: String.t()}} | {:error, refusal()}
  def subscribe(wallet, kind, target) do
    with {:kind, "webhook"} <- {:kind, kind},
         {:target, :ok} <- {:target, validate_target(target)} do
      insert(wallet, "webhook", target, Webhook.new_secret())
    else
      {:kind, "telegram"} ->
        {:error,
         {:bad_request, "a telegram subscription is made from the chat it delivers to, not here"}}

      {:kind, _} ->
        {:error, {:bad_request, "kind must be one of: telegram, webhook"}}

      {:target, {:error, reason}} ->
        {:error, {:bad_request, reason}}
    end
  end

  defp validate_target(target) do
    if byte_size(target) > @max_target,
      do: {:error, "target must be at most #{@max_target} bytes"},
      else: Webhook.validate_target(target)
  end

  @doc """
  Subscribes `wallet` to the Telegram chat `chat_id`: only for the chat that
  redeemed the wallet's link. An existing subscription of that chat stays.
  """
  @spec subscribe_chat(String.t(), String.t()) :: {:ok, String.t()} | {:error, refusal()}
  def subscribe_chat(wallet, chat_id) do
    true = Telegram.chat_id?(chat_id)

    case insert(wallet, "telegram", chat_id, nil) do
      {:ok, %{id: id}} -> {:ok, id}
      {:error, {:conflict, "already subscribed" <> _}} -> {:ok, existing_id(wallet, chat_id)}
      error -> error
    end
  end

  defp existing_id(wallet, chat_id) do
    query =
      from(s in Subscription,
        where:
          s.wallet == ^String.downcase(wallet) and s.kind == "telegram" and s.target == ^chat_id,
        select: s.id
      )

    repo().one(query)
  end

  defp insert(wallet, kind, target, secret) do
    repo = repo()
    wallet = String.downcase(wallet)

    {:ok, result} = repo.transaction(fn -> insert(repo, wallet, kind, target, secret) end)
    result
  end

  defp insert(repo, wallet, kind, target, secret) do
    with {:full, false} <- {:full, count(repo, wallet) >= @max_per_wallet},
         {:ok, sub} <- insert_new(repo, wallet, kind, target, secret) do
      {:ok, %{id: sub.id, kind: kind, secret: secret}}
    else
      {:full, true} ->
        {:error,
         {:conflict, "a wallet holds at most #{@max_per_wallet} subscriptions; delete one first"}}

      {:error, %Ecto.Changeset{}} ->
        {:error, {:conflict, "already subscribed; delete it first"}}
    end
  end

  defp count(repo, wallet) do
    query = from(s in Subscription, where: s.wallet == ^wallet)
    repo.aggregate(query, :count)
  end

  defp insert_new(repo, wallet, kind, target, secret) do
    %Subscription{wallet: wallet, kind: kind, target: target, secret: secret}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:wallet, :kind, :target],
      name: :recovery_subscriptions_target_idx
    )
    # A target twice must not abort the transaction this may be part of
    |> repo.insert(mode: :savepoint)
  end

  @doc "The wallet's subscriptions, oldest first, without targets"
  @spec list(String.t()) :: [%{id: String.t(), kind: String.t(), createdAt: DateTime.t()}]
  def list(wallet) do
    query =
      from(s in Subscription,
        where: s.wallet == ^String.downcase(wallet),
        order_by: [asc: s.inserted_at, asc: s.id],
        select: %{id: s.id, kind: s.kind, createdAt: s.inserted_at}
      )

    repo().all(query)
  end

  @doc "Removes the wallet's subscription `id`, and its sent-log with it"
  @spec unsubscribe(String.t(), String.t()) :: :ok | {:error, refusal()}
  def unsubscribe(wallet, id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         {1, _} <- wallet |> owned(uuid) |> repo().delete_all() do
      :ok
    else
      _ -> {:error, {:not_found, "no such subscription"}}
    end
  end

  defp owned(wallet, id),
    do: from(s in Subscription, where: s.id == ^id and s.wallet == ^String.downcase(wallet))

  @doc "Every subscription with its target and secret: for the sender only"
  @spec all_for_sending(String.t()) :: [Subscription.t()]
  def all_for_sending(kind), do: repo().all(from(s in Subscription, where: s.kind == ^kind))
end
