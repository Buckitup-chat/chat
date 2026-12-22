defmodule Chat.Recovery.Notifications.Delivery do
  @moduledoc """
  One pass of one channel: what is due (`Delivery.Plan`), claimed in the
  sent-log (`Delivery.SentLog`), delivered by the channel
  (`Chat.Recovery.Notifications.Channel`), and the outcome recorded.

  `Delivery.Sender` runs a pass per channel every 5 s. At least once, live
  rounds only, bounded retries: `pq_recovery_services` § Subscribing and
  sending.
  """

  use Toolbox.OriginLog

  alias Chat.Recovery.Notifications.Delivery.Plan
  alias Chat.Recovery.Notifications.Delivery.SentLog

  @parallel 5

  @doc "Delivers what is due on `channel` at `now` (unix seconds); returns how many were delivered"
  @spec pass(module(), integer()) :: non_neg_integer()
  def pass(channel, now) do
    channel
    |> Plan.due(now)
    |> Enum.filter(&SentLog.claim(&1, now))
    |> deliver_all(channel, now)
  end

  defp deliver_all(sends, channel, now) do
    sends
    |> Task.async_stream(&attempt(channel, &1, now),
      max_concurrency: @parallel,
      timeout: channel.limits().within,
      on_timeout: :kill_task
    )
    |> Enum.zip(sends)
    |> Enum.count(fn {result, send} -> record_outcome(send, result, now) end)
  end

  defp attempt(channel, %{sub: sub, payload: payload}, now) do
    channel.deliver(sub, payload, now)
  rescue
    e -> {:error, e.__struct__}
  catch
    # An exit in this linked task would take the pass down with it
    kind, reason -> {:error, {kind, reason}}
  end

  defp record_outcome(send, result, now) do
    case result do
      {:ok, :ok} ->
        SentLog.mark_sent(send, now)
        true

      failure ->
        attempts = SentLog.mark_failed(send, now)

        [
          ["failed to deliver ", send.key],
          [" (attempt ", Integer.to_string(attempts), "): "],
          failure_reason(failure)
        ]
        |> log(:warning)

        false
    end
  end

  defp failure_reason({:ok, {:error, reason}}), do: inspect(reason)
  defp failure_reason({:exit, reason}), do: inspect(reason)
end
