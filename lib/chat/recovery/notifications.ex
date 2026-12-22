defmodule Chat.Recovery.Notifications do
  @moduledoc """
  The subscriptions of this server to external recovery alerts
  (`pq_recovery_services` § External channels): subscribe, list, unsubscribe.
  The caller has already proven the wallet (`Chat.Recovery.OwnerProof`).

  - `Subscription` — the schema; `Channel` — Telegram and webhook behind one
    contract; `Delivery` — the passes that send alerts; `Telegram.Links` — the
    only way a Telegram chat gets subscribed.
  - Subscriptions are not replicated: only the server where the owner made one
    sends it. They stay in the internal unit's Postgres (`repo/0`), whichever
    unit is the Default.

  No answer carries a target, a chat id or a secret, except the webhook secret
  once, when it is made.
  """

  import Ecto.Query, only: [from: 2]

  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.Notifications.Webhook
  alias Chat.Storage.Unit

  @max_per_wallet 5
  @max_target 2048

  @type refusal :: {:bad_request | :conflict | :not_found | :unauthorized, String.t()}

  @doc """
  Subscribes `wallet` to a webhook at `target` and returns its id and HMAC
  secret, the only time the secret is shown. Telegram is refused here.
  """
  @spec subscribe(String.t(), String.t(), String.t()) ::
          {:ok, %{id: String.t(), kind: String.t(), secret: String.t()}} | {:error, refusal()}
  def subscribe(wallet, kind, target) do
    with {:kind, "webhook"} <- {:kind, kind},
         {:target, :ok} <- {:target, validate_target(target)} do
      wallet
      |> normalize_wallet()
      |> insert_within_limit("webhook", target, Webhook.new_secret())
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
  redeemed the wallet's link (`Telegram.Links`). An existing subscription of
  that chat stays.
  """
  @spec subscribe_chat(String.t(), String.t()) :: {:ok, String.t()} | {:error, refusal()}
  def subscribe_chat(wallet, chat_id) do
    true = Telegram.chat_id?(chat_id)
    wallet = normalize_wallet(wallet)

    case insert_within_limit(wallet, "telegram", chat_id, nil) do
      {:ok, %{id: id}} ->
        {:ok, id}

      {:error, {:conflict, "already subscribed" <> _}} ->
        {:ok, chat_subscription_id(wallet, chat_id)}

      error ->
        error
    end
  end

  defp chat_subscription_id(wallet, chat_id) do
    query =
      from(s in Subscription,
        where: s.wallet == ^wallet and s.kind == "telegram" and s.target == ^chat_id,
        select: s.id
      )

    repo().one(query)
  end

  # In one transaction, so two subscribes at once cannot both take the last room
  defp insert_within_limit(wallet, kind, target, secret) do
    {:ok, result} =
      repo().transaction(fn ->
        with {:full, false} <- {:full, full?(wallet)},
             {:ok, sub} <- insert_new(wallet, kind, target, secret) do
          {:ok, %{id: sub.id, kind: kind, secret: secret}}
        else
          {:full, true} ->
            {:error, full_refusal()}

          {:error, %Ecto.Changeset{}} ->
            {:error, {:conflict, "already subscribed; delete it first"}}
        end
      end)

    result
  end

  defp insert_new(wallet, kind, target, secret) do
    %Subscription{wallet: wallet, kind: kind, target: target, secret: secret}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:wallet, :kind, :target],
      name: :recovery_subscriptions_target_idx
    )
    # A target twice must not abort the transaction this may be part of
    |> repo().insert(mode: :savepoint)
  end

  @doc "The wallet's subscriptions, oldest first, without targets"
  @spec list(String.t()) :: [%{id: String.t(), kind: String.t(), createdAt: DateTime.t()}]
  def list(wallet) do
    query =
      from(s in Subscription,
        where: s.wallet == ^normalize_wallet(wallet),
        order_by: [asc: s.inserted_at, asc: s.id],
        select: %{id: s.id, kind: s.kind, createdAt: s.inserted_at}
      )

    repo().all(query)
  end

  @doc "Removes the wallet's subscription `id`, and its sent-log with it"
  @spec unsubscribe(String.t(), String.t()) :: :ok | {:error, refusal()}
  def unsubscribe(wallet, id) do
    wallet = normalize_wallet(wallet)

    with {:ok, uuid} <- Ecto.UUID.cast(id),
         query = from(s in Subscription, where: s.id == ^uuid and s.wallet == ^wallet),
         {1, _} <- repo().delete_all(query) do
      :ok
    else
      _ -> {:error, {:not_found, "no such subscription"}}
    end
  end

  @doc "Every subscription of `kind` with its target and secret: for `Delivery` only"
  @spec all_for_sending(String.t()) :: [Subscription.t()]
  def all_for_sending(kind) do
    query = from(s in Subscription, where: s.kind == ^kind)
    repo().all(query)
  end

  @doc "Whether `wallet` (normalized) holds as many subscriptions as it may"
  @spec full?(String.t()) :: boolean()
  def full?(wallet) do
    query = from(s in Subscription, where: s.wallet == ^wallet)
    repo().aggregate(query, :count) >= @max_per_wallet
  end

  @doc "The refusal of a wallet that is `full?/1`"
  @spec full_refusal() :: refusal()
  def full_refusal,
    do: {:conflict, "a wallet holds at most #{@max_per_wallet} subscriptions; delete one first"}

  @doc "A wallet as subscriptions and links key it"
  @spec normalize_wallet(String.t()) :: String.t()
  def normalize_wallet(wallet), do: String.downcase(wallet)

  @doc "Where subscriptions, the sent-log and Telegram links are kept"
  @spec repo() :: module()
  def repo, do: Unit.internal() |> Unit.repo()
end
