defmodule Chat.Recovery.Notifications do
  @moduledoc """
  The subscriptions of this server to external recovery alerts
  (`pq_recovery_services` § External channels): subscribe, list, unsubscribe.
  The caller has already proven the wallet (`Chat.Recovery.OwnerProof`).

  - `Subscription` — the schema; `Channel` — Telegram, webhook and BuckitUp
    dialog behind one contract; `Delivery` — the passes that send alerts;
    `Telegram.Links` — the only way a Telegram chat gets subscribed.
  - Subscriptions are not replicated: only the server where the owner made one
    sends it. They stay in the internal unit's Postgres (`repo/0`), whichever
    unit is the Default.

  No answer carries a target, a chat id or a secret, except the webhook secret
  once, when it is made.
  """

  import Ecto.Query, only: [from: 2]

  alias Chat.Data.Types.UserHash
  alias Chat.Recovery.Notifications.Buckitup
  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.Notifications.Webhook
  alias Chat.Storage.Unit

  @max_per_wallet 5
  @max_target 2048
  @kinds ~W(buckitup telegram webhook)

  @type refusal ::
          {:bad_request | :conflict | :not_found | :unauthorized | :witness_not_vouched,
           String.t()}
  @type created :: %{
          required(:id) => String.t(),
          required(:kind) => String.t(),
          optional(:secret) => String.t()
        }

  @doc """
  Whether `kind` is a channel and `target` within its size. Cheap, for a caller
  to ask before it hashes both for the wallet's proof.
  """
  @spec check_request(String.t(), String.t()) :: :ok | {:error, refusal()}
  def check_request(kind, target) do
    cond do
      kind not in @kinds ->
        {:error, {:bad_request, "kind must be one of: #{Enum.join(@kinds, ", ")}"}}

      byte_size(target) > @max_target ->
        {:error, {:bad_request, "target must be at most #{@max_target} bytes"}}

      true ->
        :ok
    end
  end

  @doc """
  Subscribes `wallet` to a channel, once `check_request/2` passes:
  - `"webhook"` at the URL `target`: the answer has its HMAC secret, the only
    time the secret is shown;
  - `"buckitup"`, dialog messages to the account `target` (a `user_hash`), which
    the caller has proven too. Refused while the KeyWitnessBot may not write here;
  - `"telegram"` is refused, see `subscribe_chat/2`.
  """
  @spec subscribe(String.t(), String.t(), String.t()) :: {:ok, created()} | {:error, refusal()}
  def subscribe(wallet, kind, target) do
    with :ok <- check_request(kind, target),
         do: subscribe_channel(wallet, kind, target)
  end

  defp subscribe_channel(wallet, "webhook", target), do: subscribe_webhook(wallet, target)
  defp subscribe_channel(wallet, "buckitup", target), do: subscribe_account(wallet, target)
  defp subscribe_channel(_wallet, "telegram", _target), do: {:error, telegram_refusal()}

  defp telegram_refusal,
    do: {:bad_request, "a telegram subscription is made from the chat it delivers to, not here"}

  defp subscribe_webhook(wallet, target) do
    case Webhook.validate_target(target) do
      :ok ->
        wallet
        |> normalize_wallet()
        |> insert_within_limit("webhook", target, Webhook.new_secret())

      {:error, reason} ->
        {:error, {:bad_request, reason}}
    end
  end

  defp subscribe_account(wallet, target) do
    with {:account, {:ok, user_hash}} <- {:account, UserHash.cast(target)},
         {:writes, true} <- {:writes, Buckitup.ready?()},
         {:ok, created} <-
           wallet |> normalize_wallet() |> insert_within_limit("buckitup", user_hash, nil) do
      {:ok, Map.delete(created, :secret)}
    else
      {:account, :error} ->
        {:error, {:bad_request, "target must be a user_hash"}}

      {:writes, false} ->
        {:error,
         {:witness_not_vouched,
          "the owner of this server has not vouched for its KeyWitnessBot to write dialogs"}}

      error ->
        error
    end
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
