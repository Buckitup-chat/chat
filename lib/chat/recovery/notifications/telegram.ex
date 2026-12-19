defmodule Chat.Recovery.Notifications.Telegram do
  @moduledoc """
  Delivery through this server's Telegram bot (`TM_TOKEN`). A bot token belongs
  to one server: two servers cannot both poll one bot, so a Telegram
  subscription is only ever sent by the server it was made on.

  Without a token there is no Telegram channel: a link is refused, and rows of
  existing Telegram subscriptions wait with their attempts unspent.

  `config :chat, #{inspect(__MODULE__)}, req_options: […]` is merged into every
  request (tests stub it through `Req.Test`).
  """

  alias Chat.Recovery.Config

  @api "https://api.telegram.org"
  @timeout :timer.seconds(10)

  @doc "Whether this server has a bot"
  @spec ready?() :: boolean()
  def ready?, do: Config.telegram_token() != nil

  @doc "Whether `target` is a Telegram chat id"
  @spec chat_id?(String.t()) :: boolean()
  def chat_id?(target), do: target =~ ~r/\A-?\d{1,20}\z/

  @doc """
  Calls a Bot API `method` with `params`: `{:ok, result}`, or `{:error, reason}`
  for a transport failure, an error answer or no token.
  `receive_timeout` defaults to #{@timeout} ms.
  """
  @spec call(String.t(), map(), keyword()) :: {:ok, term()} | {:error, term()}
  def call(method, params, opts \\ []) do
    case Config.telegram_token() do
      nil -> {:error, :no_token}
      token -> request(token, method, params, opts)
    end
  end

  defp request(token, method, params, opts) do
    [
      url: "#{@api}/bot#{token}/#{method}",
      json: params,
      retry: false,
      receive_timeout: Keyword.get(opts, :receive_timeout, @timeout)
    ]
    |> Keyword.merge(req_options())
    |> Req.post()
    |> case do
      {:ok, %Req.Response{body: %{"ok" => true, "result" => result}}} -> {:ok, result}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {status, description(body)}}
      # The exception's message may carry the URL, and the URL the token
      {:error, exception} -> {:error, exception.__struct__}
    end
  end

  defp description(%{"description" => "" <> text}), do: String.slice(text, 0, 200)
  defp description(_), do: nil

  @doc "One attempt to deliver an alert (`Chat.Recovery.Notifications.Payload`) to `chat_id`"
  @spec deliver(String.t(), map()) :: :ok | {:error, term()}
  def deliver(chat_id, payload) do
    "sendMessage"
    |> call(%{
      chat_id: chat_id,
      text: render(payload),
      parse_mode: "HTML",
      link_preview_options: %{is_disabled: true}
    })
    |> case do
      {:ok, _message} -> :ok
      error -> error
    end
  end

  @doc "The alert's text, in Telegram HTML"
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

  defp req_options,
    do: :chat |> Application.get_env(__MODULE__, []) |> Keyword.get(:req_options, [])
end
