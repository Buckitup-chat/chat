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
    executeAfter: #{payload |> Map.get(:executeAfter) |> time()}
    expiresAt: #{payload |> Map.get(:expiresAt) |> time()}
    event: #{payload.eventId}

    If this is not you, veto before executeAfter.\
    """
  end

  defp headline("RECOVERY_STARTED"), do: "Recovery of your secret has started."
  defp headline("QUORUM_REACHED"), do: "Recovery of your secret has reached its quorum."

  # The chain sets both times once the round has its quorum
  defp time(nil), do: "set once the quorum is reached"

  defp time(unix) do
    date = unix |> String.to_integer() |> DateTime.from_unix!()

    "#{unix} (#{Calendar.strftime(date, "%Y-%m-%d %H:%M UTC")})"
  end
end
