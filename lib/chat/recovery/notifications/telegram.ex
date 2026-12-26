defmodule Chat.Recovery.Notifications.Telegram do
  @moduledoc """
  The Telegram channel (`Chat.Recovery.Notifications.Channel`): alerts sent
  through this server's bot (`TM_TOKEN`). Without a token there is no channel:
  links are refused and Telegram deliveries wait, attempts unspent.

  Siblings under `Telegram.`: `Api` calls the Bot API, `Message` renders an
  alert, `Bot` long-polls for `/start <code>`, `Links` sells and redeems the
  one-time codes (`Link`). A bot token belongs to one server, so a Telegram
  subscription is only ever sent by the server it was made on.
  """

  @behaviour Chat.Recovery.Notifications.Channel

  alias Chat.Recovery.Config
  alias Chat.Recovery.Notifications.Telegram.Api
  alias Chat.Recovery.Notifications.Telegram.Message

  @impl true
  def kind, do: "telegram"

  @impl true
  def ready?, do: Config.telegram_token() != nil

  @impl true
  def limits, do: %{within: :timer.seconds(15), per_wallet: :infinity}

  @impl true
  def deliver(%{target: chat_id}, payload, _now) do
    "sendMessage"
    |> Api.call(%{
      chat_id: chat_id,
      text: Message.render(payload),
      parse_mode: "HTML",
      link_preview_options: %{is_disabled: true}
    })
    |> case do
      {:ok, _message} -> :ok
      error -> error
    end
  end

  @doc "Whether `target` is a Telegram chat id"
  @spec chat_id?(String.t()) :: boolean()
  def chat_id?(target), do: target =~ ~r/\A-?\d{1,20}\z/
end
