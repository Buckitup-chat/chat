defmodule Chat.Recovery.Notifications.Telegram.Api do
  @moduledoc """
  Calls to the Bot API of this server's bot (`TM_TOKEN`), for the channel
  (`Chat.Recovery.Notifications.Telegram`) and the bot (`Telegram.Bot`).

  `config :chat, #{inspect(__MODULE__)}, req_options: […]` is merged into every
  request (tests stub it through `Req.Test`).
  """

  alias Chat.Recovery.Config

  @api "https://api.telegram.org"
  @timeout :timer.seconds(10)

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

  defp req_options,
    do: :chat |> Application.get_env(__MODULE__, []) |> Keyword.get(:req_options, [])
end
