defmodule Chat.Recovery.Notifications.TelegramBotTest do
  @moduledoc "Not async: the recovery config, the bot's name and the channels' stubs are one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNotificationFixtures
  import Chat.Test.RecoveryReadApiFixtures, only: [configure_chain: 1]
  import Chat.Test.RecoveryReleaseFixtures, only: [wallet: 0]
  import Support.RetryHelper, only: [retry_until: 2]

  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.TelegramBot
  alias Chat.Recovery.Notifications.TelegramLinks
  alias Chat.TimeKeeper

  @link "/recovery/api/notifications/telegram/link"

  setup do
    configure_chain(%{telegram_token: "123:token"})
    stub_channels()
    Req.Test.set_req_test_to_shared()
    on_exit(&Req.Test.set_req_test_to_private/0)

    %{owner: wallet()}
  end

  test "a link bought by the wallet subscribes the private chat that presses Start, once",
       %{conn: conn, owner: owner} do
    bot = start_bot([])

    assert %{"url" => "https://t.me/bkt_alerts_bot?start=" <> code, "expiresAt" => expires} =
             conn |> post(@link, proof(owner, :link)) |> json_response(201)

    assert {:ok, %DateTime{}, 0} = DateTime.from_iso8601(expires)

    Agent.update(
      bot,
      &(&1 ++ [[start(1, 4242, "/start #{code}")], [start(2, 777, "/start #{code}")]])
    )

    assert reply_to(4242) =~ "Recovery alerts for #{owner.address} are on"
    assert reply_to(777) =~ "used or expired"
    assert [%{kind: "telegram"}] = Notifications.list(owner.address)
  end

  test "a group chat cannot subscribe; /start alone points to the app", %{owner: owner} do
    {:ok, %{url: url}} = TelegramLinks.buy(owner.address, 1, "bot", TimeKeeper.now_unix())
    [_, code] = String.split(url, "start=")
    start_bot([[start(1, -100, "/start #{code}", "group")], [start(2, 5, "/start")]])

    assert reply_to(-100) =~ "only be connected in a private chat"
    assert reply_to(5) =~ "Open BuckitUp"
    assert [] == Notifications.list(owner.address)
  end

  test "one proof buys one link; a wallet holds at most 3 unused; a link expires",
       %{conn: conn, owner: owner} do
    start_bot([])
    now = TimeKeeper.now_unix()
    params = proof(owner, :link, ts: now)

    assert conn |> post(@link, params) |> json_response(201)

    assert %{"message" => "this proof was already used"} =
             conn |> post(@link, params) |> json_response(409)

    for ts <- [now - 1, now - 2],
        do: conn |> post(@link, proof(owner, :link, ts: ts)) |> json_response(201)

    assert %{"message" => "a wallet holds at most 3 unused links"} =
             conn |> post(@link, proof(owner, :link, ts: now - 3)) |> json_response(409)

    {:ok, %{url: url}} = TelegramLinks.buy(wallet().address, 1, "bot", now - 601)
    [_, code] = String.split(url, "start=")
    assert {:error, :unknown_code} == TelegramLinks.redeem(code, "1", now)
  end

  test "a code refused for a full wallet works once it has room", %{owner: owner} do
    code = buy_code(owner, 1)
    ids = for n <- 1..5, do: subscribe_webhook(owner, "https://hooks.example.com/#{n}")
    now = TimeKeeper.now_unix()

    assert {:error, {:conflict, "a wallet holds at most 5" <> _}} =
             TelegramLinks.redeem(code, "4242", now)

    :ok = Notifications.unsubscribe(owner.address, hd(ids))
    assert {:ok, String.downcase(owner.address)} == TelegramLinks.redeem(code, "4242", now)
    assert {:error, :unknown_code} == TelegramLinks.redeem(code, "4242", now)
  end

  test "a chat already subscribed redeems a second code", %{owner: owner} do
    now = TimeKeeper.now_unix()

    for ts <- 1..2 do
      code = buy_code(owner, ts)
      assert {:ok, _wallet} = TelegramLinks.redeem(code, "4242", now)
    end

    assert [%{kind: "telegram"}] = Notifications.list(owner.address)
  end

  defp buy_code(owner, proof_ts) do
    {:ok, %{url: url}} = TelegramLinks.buy(owner.address, proof_ts, "bot", TimeKeeper.now_unix())
    url |> String.split("start=") |> List.last()
  end

  # The bot polls updates handed to it by `updates`, an Agent of lists
  defp start_bot(updates) do
    {:ok, agent} = Agent.start_link(fn -> updates end)

    stub_telegram(fn method, _params ->
      case method do
        "getMe" -> %{"username" => "bkt_alerts_bot"}
        "getUpdates" -> next_updates(agent)
        "sendMessage" -> %{}
      end
    end)

    start_supervised!({TelegramBot, poll_timeout: 0})
    await_username()

    agent
  end

  # Links are refused until the bot knows its name
  defp await_username, do: retry_until(1_000, fn -> assert TelegramBot.username() end)

  defp next_updates(agent) do
    case Agent.get_and_update(agent, fn list -> Enum.split(list, 1) end) do
      [batch] ->
        batch

      [] ->
        Process.sleep(20)
        []
    end
  end

  defp start(update_id, chat_id, text, type \\ "private") do
    %{
      "update_id" => update_id,
      "message" => %{"chat" => %{"id" => chat_id, "type" => type}, "text" => text}
    }
  end

  defp reply_to(chat_id) do
    receive do
      {:telegram, "sendMessage", %{"chat_id" => ^chat_id, "text" => text}} -> text
    after
      1_000 -> ""
    end
  end
end
