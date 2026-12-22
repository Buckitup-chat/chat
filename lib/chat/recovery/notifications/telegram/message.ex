defmodule Chat.Recovery.Notifications.Telegram.Message do
  @moduledoc """
  The text of an alert (`Delivery.Payload`) in Telegram HTML, as the channel
  (`Chat.Recovery.Notifications.Telegram`) sends it.
  """

  @doc "The alert's text"
  @spec render(map()) :: String.t()
  def render(payload) do
    head =
      "secret <code>#{short(payload.secretId)}</code> · owner <code>#{short(payload.owner)}</code>\n"

    case payload.type do
      "RECOVERY_STARTED" ->
        "🔐 <b>Recovery started</b> for your secret\n" <>
          head <> "\nIf you did not start this, <b>cancel it now</b> to keep control."

      "QUORUM_REACHED" ->
        "⏳ <b>Recovery quorum reached</b> for your secret\n" <>
          head <>
          "The recipient may decrypt from <b>#{payload |> Map.get(:executeAfter) |> time()}</b> " <>
          "until <b>#{payload |> Map.get(:expiresAt) |> time()}</b>.\n\n" <>
          "If this is unauthorized, <b>cancel before then</b>; cancelling inside the window ends it early."
    end
  end

  defp short(id) when byte_size(id) > 12,
    do: String.slice(id, 0, 8) <> "…" <> String.slice(id, -4, 4)

  defp short(id), do: id

  defp time(nil), do: "unknown"

  defp time(unix) do
    unix
    |> String.to_integer()
    |> DateTime.from_unix!()
    |> Calendar.strftime("%Y-%m-%d %H:%M UTC")
  end
end
