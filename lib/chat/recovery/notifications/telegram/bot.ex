defmodule Chat.Recovery.Notifications.Telegram.Bot do
  @moduledoc """
  The Telegram door to subscriptions: long-polls this server's bot for
  `/start <code>` and subscribes the chat that sent it for the wallet that
  bought the code (`Telegram.Links`). The chat consents by pressing Start, the
  wallet by the signature that bought the code.

  Only a private chat may subscribe: in a group, a link pressed by anyone
  would send the owner's alerts to everybody in it. `/start` without a code
  points the user to the app.

  At start it asks the bot's name (`getMe`) for the links. A failed call is
  retried with backoff; the process stays up. Runs under
  `Chat.Recovery.Connectivity` while notifications are enabled and `TM_TOKEN`
  is set.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Config
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.Notifications.Telegram.Api
  alias Chat.Recovery.Notifications.Telegram.Links
  alias Chat.TimeKeeper

  @username {__MODULE__, :username}
  @defaults [poll_timeout: 25, max_backoff: :timer.minutes(5)]

  @doc "The bot as a service of the connectivity switch"
  def service do
    {:telegram_bot, fn -> {__MODULE__, []} end,
     fn -> Config.enabled?(:notifications) and Telegram.ready?() end}
  end

  @doc "The bot's username while it runs, for links; `nil` otherwise"
  @spec username() :: String.t() | nil
  def username do
    if Process.whereis(__MODULE__), do: :persistent_term.get(@username, nil)
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    opts = @defaults |> Keyword.merge(opts) |> Map.new()
    :persistent_term.erase(@username)

    {:ok, %{opts: opts, offset: nil, failures: 0}, {:continue, :poll}}
  end

  @impl true
  def handle_continue(:poll, state), do: poll(state)

  @impl true
  def handle_info(message, state) do
    case message do
      :poll -> poll(state)
      _ -> {:noreply, state}
    end
  end

  defp poll(state) do
    with :ok <- ensure_username(),
         {:ok, updates} <- updates(state) do
      Enum.each(updates, &handle_update/1)
      offset = next_offset(updates, state.offset)

      {:noreply, %{state | offset: offset, failures: 0}, {:continue, :poll}}
    else
      {:error, reason} -> backoff(state, reason)
    end
  end

  defp ensure_username do
    case :persistent_term.get(@username, nil) do
      nil -> fetch_username()
      _ -> :ok
    end
  end

  defp fetch_username do
    case Api.call("getMe", %{}) do
      {:ok, %{"username" => "" <> name}} -> :persistent_term.put(@username, name)
      {:ok, _} -> {:error, :no_username}
      error -> error
    end
  end

  defp updates(state) do
    timeout = state.opts.poll_timeout

    Api.call(
      "getUpdates",
      %{offset: state.offset, timeout: timeout, allowed_updates: ["message"]},
      receive_timeout: :timer.seconds(timeout + 10)
    )
  end

  defp next_offset([], offset), do: offset
  defp next_offset(updates, _offset), do: (updates |> List.last() |> Map.fetch!("update_id")) + 1

  defp backoff(state, reason) do
    failures = state.failures + 1
    delay = min(:timer.seconds(2) * Integer.pow(2, failures - 1), state.opts.max_backoff)
    ["telegram poll failed: ", inspect(reason)] |> log(:warning)
    Process.send_after(self(), :poll, delay)

    {:noreply, %{state | failures: failures}}
  end

  # A bad update must not stop the bot: it is logged and skipped
  defp handle_update(update) do
    case update do
      %{"message" => %{"chat" => %{"id" => chat_id, "type" => type}, "text" => "" <> text}} ->
        text |> command() |> answer(type, Integer.to_string(chat_id)) |> reply(chat_id)

      _ ->
        :ok
    end
  rescue
    e -> ["telegram update failed: ", Exception.message(e)] |> log(:warning)
  end

  defp command(text) do
    case String.split(text) do
      ["/start" <> _, code | _] -> {:start, code}
      ["/start" <> _] -> :start
      _ -> :other
    end
  end

  defp answer(command, chat_type, chat_id) do
    case {command, chat_type} do
      {{:start, _code}, type} when type != "private" ->
        "Recovery alerts can only be connected in a private chat with me."

      {{:start, code}, _} ->
        code |> Links.redeem(chat_id, TimeKeeper.now_unix()) |> redeemed()

      {_, _} ->
        "Open BuckitUp and connect Telegram from the recovery alerts settings."
    end
  end

  defp redeemed(result) do
    case result do
      {:ok, wallet} -> "Recovery alerts for #{wallet} are on in this chat."
      {:error, :unknown_code} -> "This link is used or expired. Get a new one in BuckitUp."
      {:error, {_status, message}} -> "Could not connect alerts: #{message}."
    end
  end

  defp reply(text, chat_id) do
    with {:error, reason} <- Api.call("sendMessage", %{chat_id: chat_id, text: text}) do
      ["telegram reply failed: ", inspect(reason)] |> log(:warning)
    end
  end
end
