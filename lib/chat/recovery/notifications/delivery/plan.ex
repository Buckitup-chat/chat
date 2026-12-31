defmodule Chat.Recovery.Notifications.Delivery.Plan do
  @moduledoc """
  What a pass of one channel delivers: each live alert of each subscribed
  wallet (`Chat.Recovery.ReadApi.alerts/1`) for each of the wallet's
  subscriptions, unless its sent-log row is not due (`Delivery.SentLog.due?/2`),
  and at most the channel's `per_wallet` of one wallet.

  The alerts are asked again on every pass, so an alert whose round closed is
  neither sent nor retried. While the index catches up there are none: they wait,
  no attempt spent. Part of `Chat.Recovery.Notifications.Delivery`.
  """

  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.Delivery.Payload
  alias Chat.Recovery.Notifications.Delivery.SentLog
  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Recovery.ReadApi

  @typedoc "One alert for one subscription, with its sent-log row, `nil` before the first attempt"
  @type send :: %{
          key: String.t(),
          sub: Subscription.t(),
          payload: map(),
          log: SentLog.t() | nil
        }

  @doc "The deliveries due on `channel` at `now`"
  @spec due(module(), integer()) :: [send()]
  def due(channel, now) do
    channel
    |> subscriptions()
    |> Enum.group_by(& &1.wallet)
    |> Enum.flat_map(fn {wallet, subs} ->
      wallet
      |> sends_to(subs)
      |> attach_logs()
      |> Enum.filter(&SentLog.due?(&1.log, now))
      |> limit_per_wallet(channel.limits().per_wallet)
    end)
  end

  defp subscriptions(channel) do
    if channel.ready?(),
      do: Notifications.all_for_sending(channel.kind()),
      else: []
  end

  defp sends_to(wallet, subs) do
    for alert <- live_alerts(wallet), sub <- subs do
      %{
        key: SentLog.key(alert.eventId, sub.id),
        sub: sub,
        payload: Payload.from_alert(alert, wallet)
      }
    end
  end

  defp live_alerts(wallet) do
    case ReadApi.alerts(wallet) do
      {:ok, alerts} -> alerts
      {:error, _} -> []
    end
  end

  defp attach_logs(sends) do
    logs = sends |> Enum.map(& &1.key) |> SentLog.by_keys()

    Enum.map(sends, &Map.put(&1, :log, logs[&1.key]))
  end

  defp limit_per_wallet(sends, :infinity), do: sends
  defp limit_per_wallet(sends, count), do: Enum.take(sends, count)
end
