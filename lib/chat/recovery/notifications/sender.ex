defmodule Chat.Recovery.Notifications.Sender do
  @moduledoc """
  Sends the live alerts of this server's subscriptions (`pq_recovery_services`
  § External channels): every `tick_every` ms (5 s), for each subscribed
  wallet, the alerts of its live rounds (`Chat.Recovery.ReadApi.alerts/1`) go
  to each of its subscriptions.

  - **Once.** Each alert and subscription has a sent-log row keyed
    `event_id ":" subscription_id`, unique in Postgres, so restarts and
    re-indexing never send one event twice.
  - **Only live rounds.** The alerts are asked again on every pass, so an event
    whose round closed is not sent, nor retried, whenever it is read.
  - **Bounded retries.** A failed delivery is tried again after 30 s, doubling,
    5 attempts in all, then dropped with a warning: a late alert still serves
    within the timelock, and a dead target stops costing anything.
  - **Claimed.** A row is leased 60 s before its delivery, so neither a slow
    pass nor a second sender of the same database sends it twice.
  - A Telegram subscription waits, attempts unspent, while this server has no
    bot token.

  Runs under `Chat.Recovery.Connectivity` while `NOTIFICATIONS_ENABLED`: from
  boot on a server, while there is internet on a device.
  """

  use GenServer

  use Toolbox.OriginLog

  import Ecto.Query, only: [from: 2]

  alias Chat.Db
  alias Chat.Recovery.Config
  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.SentLog
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.Notifications.Webhook
  alias Chat.Recovery.ReadApi
  alias Chat.TimeKeeper

  @defaults [tick_every: :timer.seconds(5)]
  @max_attempts 5
  @retry_base 30
  @lease 60
  @parallel 5
  @deliver_within :timer.seconds(15)

  @doc "The sender as a service of the connectivity switch"
  def service,
    do: {:notifications, fn -> {__MODULE__, []} end, fn -> Config.enabled?(:notifications) end}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    tick_every = @defaults |> Keyword.merge(opts) |> Keyword.fetch!(:tick_every)
    schedule(tick_every)

    {:ok, %{tick_every: tick_every}}
  end

  @impl true
  def handle_info(message, state) do
    case message do
      :tick ->
        pass()
        schedule(state.tick_every)

      _ ->
        :ok
    end

    {:noreply, state}
  end

  defp schedule(tick_every), do: Process.send_after(self(), :tick, tick_every)

  # The database may be down or starting: the next pass tries again
  defp pass do
    run(TimeKeeper.now_unix())
  rescue
    e -> ["pass failed: ", Exception.message(e)] |> log(:warning)
  catch
    :exit, reason -> ["pass failed: ", inspect(reason)] |> log(:warning)
  end

  @doc "One pass at `now` (unix seconds): delivers what is due, returns how many were delivered"
  @spec run(integer()) :: non_neg_integer()
  def run(now) do
    repo = Db.repo()

    repo
    |> Notifications.all_for_sending()
    |> Enum.filter(&channel_ready?/1)
    |> Enum.group_by(& &1.wallet)
    |> Enum.flat_map(fn {wallet, subs} -> due(repo, wallet, subs, now) end)
    |> Enum.filter(&claim(repo, &1, now))
    |> deliver_all(repo, now)
  end

  defp channel_ready?(%{kind: "telegram"}), do: Telegram.ready?()
  defp channel_ready?(%{kind: "webhook"}), do: true

  # Each live alert of the wallet for each of its subscriptions, unless sent,
  # given up on or not due yet
  defp due(repo, wallet, subs, now) do
    case ReadApi.alerts(wallet) do
      {:ok, alerts} ->
        sends = for alert <- alerts, sub <- subs, do: send_of(alert, sub, wallet)
        logs = logs(repo, Enum.map(sends, & &1.key))

        for send <- sends, log <- [logs[send.key]], due?(log, now), do: Map.put(send, :log, log)

      {:error, _} ->
        []
    end
  end

  defp send_of(alert, sub, wallet),
    do: %{key: alert.eventId <> ":" <> sub.id, sub: sub, payload: payload(alert, wallet)}

  defp logs(repo, keys) do
    query = from(l in SentLog, where: l.key in ^keys)

    query
    |> repo.all()
    |> Map.new(&{&1.key, &1})
  end

  defp due?(nil, _now), do: true

  defp due?(log, now),
    do: is_nil(log.sent_at) and log.attempts < @max_attempts and log.next_attempt_at <= now

  @doc """
  What every channel is told of an alert: the webhook body without `ts`.
  `executeAfter` and `expiresAt` are decimal strings, as in the TypeScript
  backend, and only on `QUORUM_REACHED`.
  """
  @spec payload(map(), String.t()) :: map()
  def payload(alert, owner) do
    base = %{
      eventId: alert.eventId,
      type: alert.type,
      chainId: alert.chainId,
      contract: alert.contract,
      secretId: alert.secretId,
      owner: String.downcase(owner),
      round: alert.round
    }

    case alert do
      %{type: "QUORUM_REACHED", executeAfter: after_ts, expiresAt: expires}
      when is_integer(after_ts) and is_integer(expires) ->
        base
        |> Map.merge(%{
          executeAfter: Integer.to_string(after_ts),
          expiresAt: Integer.to_string(expires)
        })

      _ ->
        base
    end
  end

  # The lease makes the delivery this pass's and nobody else's
  defp claim(repo, send, now) do
    case send.log do
      nil ->
        row = %{
          key: send.key,
          subscription_id: send.sub.id,
          event_id: send.payload.eventId,
          next_attempt_at: now + @lease,
          inserted_at: DateTime.utc_now(:second)
        }

        SentLog
        |> repo.insert_all([row], on_conflict: :nothing, conflict_target: :key)
        |> then(&match?({1, _}, &1))

      log ->
        log
        |> unsent_due(now)
        |> repo.update_all(set: [next_attempt_at: now + @lease])
        |> then(&match?({1, _}, &1))
    end
  end

  defp unsent_due(log, now),
    do:
      from(l in SentLog,
        where: l.key == ^log.key and is_nil(l.sent_at) and l.next_attempt_at <= ^now
      )

  defp deliver_all(sends, repo, now) do
    sends
    |> Task.async_stream(&attempt(&1, now),
      max_concurrency: @parallel,
      timeout: @deliver_within,
      on_timeout: :kill_task
    )
    |> Enum.zip(sends)
    |> Enum.count(fn {result, send} -> settle(repo, send, result, now) end)
  end

  defp attempt(%{sub: sub, payload: payload}, now) do
    case sub.kind do
      "telegram" -> Telegram.deliver(sub.target, payload)
      "webhook" -> Webhook.deliver(sub.target, payload, sub.secret, now)
    end
  rescue
    e -> {:error, e.__struct__}
  end

  defp settle(repo, send, result, now) do
    case result do
      {:ok, :ok} ->
        set(repo, send.key, sent_at: now)
        true

      failure ->
        attempts = attempts(send.log) + 1
        retry_at = now + @retry_base * Integer.pow(2, attempts - 1)
        set(repo, send.key, attempts: attempts, next_attempt_at: retry_at)

        [
          "failed to deliver ",
          send.key,
          " (attempt ",
          Integer.to_string(attempts),
          "): ",
          reason(failure)
        ]
        |> log(:warning)

        false
    end
  end

  defp attempts(nil), do: 0
  defp attempts(log), do: log.attempts

  defp reason({:ok, {:error, reason}}), do: inspect(reason)
  defp reason({:exit, reason}), do: inspect(reason)

  defp set(repo, key, changes) do
    query = from(l in SentLog, where: l.key == ^key)
    repo.update_all(query, set: changes)
  end
end
