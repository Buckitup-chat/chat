defmodule Chat.Recovery.Notifications.SenderTest do
  @moduledoc "Not async: the recovery config and the channels' stubs are one per VM."

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryAlertFixtures
  import Chat.Test.RecoveryNotificationFixtures
  import Chat.Test.RecoveryReadApiFixtures, only: [configure_chain: 1]
  import Chat.Test.RecoveryReleaseFixtures, only: [wallet: 0]

  alias Chat.Recovery.Indexer.IndexedEvent
  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.Sender
  alias Chat.Recovery.Notifications.SentLog
  alias Chat.Repo
  alias Chat.TimeKeeper

  @moduletag :capture_log

  setup do
    configure_chain(%{telegram_token: "123:token"})
    stub_channels()
    stub_telegram()
    stub_webhook()

    %{owner: wallet(), now: TimeKeeper.now_unix()}
  end

  # Started, then the quorum: two events of one live round
  defp time_lock(owner, now),
    do: secret_events(owner.address, secret_id(), [{1, {:quorum, now + 3600, now + 7200}}])

  test "one subscription: one Telegram message per live event, none on the next pass",
       %{owner: owner, now: now} do
    owner |> time_lock(now) |> index()
    subscribe_telegram(owner, "4242")

    assert 2 == Sender.run(now)
    assert ~W(QUORUM_REACHED RECOVERY_STARTED) == sent_types() |> Enum.sort()

    assert 0 == Sender.run(now + 10)
    refute_received {:telegram, "sendMessage", _}
  end

  test "no message for a round that is over", %{owner: owner, now: now} do
    [
      [{1, :cancelled}],
      [{1, {:quorum, now - 20, now - 10}}],
      [{1, :voting}, :revoked]
    ]
    |> Enum.flat_map(&secret_events(owner.address, secret_id(), &1))
    |> index()

    subscribe_telegram(owner)

    assert 0 == Sender.run(now)
    refute_received {:telegram, "sendMessage", _}
    assert [] == Repo.all(SentLog)
  end

  test "re-indexing the same blocks sends nothing twice", %{owner: owner, now: now} do
    events = time_lock(owner, now)
    index(events)
    subscribe_telegram(owner)
    assert 2 == Sender.run(now)
    assert [_, _] = sent_messages()

    Repo.delete_all(IndexedEvent)
    index(events, 501..1_000)
    index(events, 1..500)

    assert 0 == Sender.run(now + 10)
    refute_received {:telegram, "sendMessage", _}
  end

  test "each subscription of the wallet gets each event once; no other wallet's",
       %{owner: owner, now: now} do
    other = wallet()
    index(time_lock(owner, now) ++ time_lock(other, now))
    subscribe_telegram(owner, "1")
    subscribe_webhook(owner)

    assert 4 == Sender.run(now)
    assert ["1", "1"] == sent_chats()
    assert [_, _] = webhooks()
  end

  test "a failed delivery is retried after 30 s doubling, 5 attempts in all",
       %{owner: owner, now: now} do
    owner.address |> secret_events(secret_id(), [{1, :voting}]) |> index()
    stub_webhook(500)
    subscribe_webhook(owner)

    attempts =
      [0, 10, 30, 60, 89, 90, 120, 210, 400, 1_000]
      |> Enum.map(fn offset ->
        assert 0 == Sender.run(now + offset)
        length(webhooks())
      end)

    # At 0, 30, 90, 210 and 450 (here 1000); never at 10, 60, 89, 120 or 400
    assert [1, 0, 1, 0, 0, 1, 0, 1, 0, 1] == attempts
    assert [%SentLog{attempts: 5, sent_at: nil}] = Repo.all(SentLog)
    assert 0 == Sender.run(now + 100_000)
    assert [] == webhooks()
  end

  test "a round that closed before the retry is not retried", %{owner: owner, now: now} do
    id = secret_id()
    owner.address |> secret_events(id, [{1, :voting}]) |> index()
    stub_webhook(500)
    subscribe_webhook(owner)
    assert 0 == Sender.run(now)
    assert [_] = webhooks()

    owner.address |> secret_events(id, [{1, :cancelled}]) |> index()

    assert 0 == Sender.run(now + 30)
    assert [] == webhooks()
  end

  test "a Telegram subscription waits, attempts unspent, while there is no bot token",
       %{owner: owner, now: now} do
    owner.address |> secret_events(secret_id(), [{1, :voting}]) |> index()
    subscribe_telegram(owner)
    configure_chain(%{telegram_token: nil})

    assert 0 == Sender.run(now)
    assert [] == Repo.all(SentLog)

    configure_chain(%{telegram_token: "123:token"})
    assert 1 == Sender.run(now + 600)
  end

  test "an unsubscribed channel loses its sent-log and gets nothing more",
       %{owner: owner, now: now} do
    owner |> time_lock(now) |> index()
    id = subscribe_webhook(owner)
    assert 2 == Sender.run(now)
    assert [_, _] = webhooks()

    assert :ok == Notifications.unsubscribe(owner.address, id)

    assert [] == Repo.all(SentLog)
    assert 0 == Sender.run(now + 10)
  end

  defp sent_types do
    sent_messages()
    |> Enum.map(fn %{"text" => text} ->
      if text =~ "quorum reached", do: "QUORUM_REACHED", else: "RECOVERY_STARTED"
    end)
  end

  defp sent_chats, do: sent_messages() |> Enum.map(& &1["chat_id"]) |> Enum.sort()

  defp sent_messages(acc \\ []) do
    receive do
      {:telegram, "sendMessage", params} -> sent_messages([params | acc])
    after
      0 -> acc
    end
  end

  defp webhooks(acc \\ []) do
    receive do
      {:webhook, _url, _headers, body} -> webhooks([body | acc])
    after
      0 -> acc
    end
  end
end
