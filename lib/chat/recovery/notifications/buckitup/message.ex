defmodule Chat.Recovery.Notifications.Buckitup.Message do
  @moduledoc """
  The text of an alert (`Delivery.Payload`) as a dialog message
  (`Chat.Recovery.Notifications.Buckitup`).

  The server cannot tell who started a round, so the owner recovering and the
  owner being robbed read the same text.
  """

  @doc "The alert's text"
  @spec render(map()) :: String.t()
  def render(payload) do
    """
    #{headline(payload.type)}

    secret: #{payload.secretId}
    round: #{payload.round}
    type: #{payload.type}
    #{times(payload)}event: #{payload.eventId}

    #{veto(payload.type)}\
    """
  end

  defp headline("RECOVERY_STARTED"), do: "Recovery of your secret has started."
  defp headline("QUORUM_REACHED"), do: "Recovery of your secret has reached its quorum."

  # The payload has both times on `QUORUM_REACHED` alone
  defp times(%{executeAfter: execute_after, expiresAt: expires_at}),
    do: "executeAfter: #{time(execute_after)}\nexpiresAt: #{time(expires_at)}\n"

  defp times(_payload), do: ""

  defp veto("RECOVERY_STARTED"), do: "If this is not you, veto now."

  defp veto("QUORUM_REACHED"),
    do:
      "If this is not you, veto before executeAfter. Until expiresAt a veto still ends the access."

  defp time(unix) do
    date = unix |> String.to_integer() |> DateTime.from_unix!()

    "#{unix} (#{Calendar.strftime(date, "%Y-%m-%d %H:%M UTC")})"
  end
end
