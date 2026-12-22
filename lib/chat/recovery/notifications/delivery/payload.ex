defmodule Chat.Recovery.Notifications.Delivery.Payload do
  @moduledoc """
  What every channel is told of an alert: the webhook body without `ts`
  (`pq_recovery_services` § Subscribing and sending). `Webhook` posts it,
  `Telegram.Message` renders it.
  """

  @doc """
  The payload of `alert` for the wallet `owner`. `executeAfter` and
  `expiresAt` are decimal strings, as in the TypeScript backend, and only on
  `QUORUM_REACHED`.
  """
  @spec from_alert(map(), String.t()) :: map()
  def from_alert(alert, owner) do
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
end
