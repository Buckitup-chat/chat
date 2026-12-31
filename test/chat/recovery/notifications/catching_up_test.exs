defmodule Chat.Recovery.Notifications.CatchingUpTest do
  @moduledoc """
  Alerts while the index is behind the chain, with the real indexer reading it.
  Not async: one named indexer, the recovery config and the channels' stubs.
  """

  use ChatWeb.DataCase, async: false

  import ExUnit.CaptureLog

  import Chat.Test.RecoveryNotificationFixtures
  import Chat.Test.RecoveryReadApiFixtures, only: [configure_chain: 1, recorded: 0]

  alias Chat.Recovery.Indexer
  alias Chat.Recovery.Indexer.CaughtUp
  alias Chat.Recovery.Notifications.Delivery
  alias Chat.Recovery.Notifications.Delivery.Sender
  alias Chat.Recovery.Notifications.Delivery.SentLog
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.ReadApi
  alias Chat.Test.RecoveryChain
  alias Chat.TimeKeeper
  alias RecoveryCore.Eth.Abi

  @moduletag :capture_log

  # The start is in the first range the indexer reads, the cancellation in a later one
  @start_block 1_000
  @cancelled_at 4_000
  @last 5_000
  @head @last + 5

  setup {Req.Test, :set_req_test_to_shared}

  setup do
    configure_chain(%{telegram_token: "123:token", start_block: @start_block, reorg_depth: 64})
    stub_channels()
    stub_telegram()

    on_exit(&CaughtUp.forget/0)

    [added, started, cancelled] = round_logs()
    {:ok, %{args: %{owner: owner}}} = Abi.decode_log(added)
    subscribe_telegram(%{address: owner})

    %{
      owner: owner,
      live: [added, started],
      cancelled: [added, started, at_block(cancelled, @cancelled_at)]
    }
  end

  test "a round cancelled while offline alerts nobody, not even halfway through the catch-up",
       %{owner: owner, cancelled: logs} do
    RecoveryChain.stub(@head, logs, refuse_from: @cancelled_at)
    start_indexer()
    wait_until_indexed!(&(&1 >= 2_999))

    assert 0 == deliver()

    RecoveryChain.stub(@head, logs)
    wait_until_indexed!(&(&1 == @last))
    wait_until_caught_up!()

    assert 0 == deliver()
    assert {:ok, []} == ReadApi.alerts(owner)
    assert [] == Repo.all(SentLog)
  end

  test "a round still live is alerted once the index has caught up", %{owner: owner, live: logs} do
    RecoveryChain.stub(@head, logs, refuse_from: @cancelled_at)
    start_indexer()
    wait_until_indexed!(&(&1 >= 2_999))

    assert {:error, :catching_up} == ReadApi.alerts(owner)
    assert 0 == deliver()

    RecoveryChain.stub(@head, logs)
    wait_until_caught_up!()

    assert {:ok, [%{type: "RECOVERY_STARTED"}]} = ReadApi.alerts(owner)
    assert 1 == deliver()
  end

  describe "once caught up," do
    setup %{live: logs} do
      RecoveryChain.stub(@head, logs)
      start_indexer()
      wait_until_caught_up!()
    end

    test "an RPC that fails for minutes holds nothing back, one that fails for longer does" do
      RecoveryChain.stub_answers(fn _ ->
        %{"error" => %{"code" => -32_000, "message" => "busy"}}
      end)

      await_running_pass()

      caught_up_minutes_ago(11)
      assert 0 == deliver()

      caught_up_minutes_ago(9)
      assert 1 == deliver()
    end

    test "more new blocks than one pass reads hold alerts back at once",
         %{owner: owner, cancelled: [added, started, cancelled]} do
      logs = [at_block(added, 5_500), at_block(started, 5_501), at_block(cancelled, 8_000)]

      RecoveryChain.stub(@head + 5_000, logs, refuse_from: 8_000)
      wait_until_indexed!(&(&1 >= 7_000))
      await_running_pass()

      assert 0 == deliver()

      RecoveryChain.stub(@head + 5_000, logs)
      wait_until_indexed!(&(&1 == @last + 5_000))
      wait_until_caught_up!()

      assert 0 == deliver()
      assert {:ok, []} == ReadApi.alerts(owner)
    end

    test "it stays so while the chain has no new block" do
      caught_up_minutes_ago(11)

      wait_until_caught_up!()
    end

    test "an RPC node that lags behind the index does not count as the head", %{live: logs} do
      RecoveryChain.stub(@head - 1, logs)
      await_running_pass()
      caught_up_minutes_ago(11)
      Process.sleep(50)

      assert 0 == deliver()
    end

    test "a restart starts over", %{owner: owner, live: logs} do
      stop_supervised!(Indexer)
      RecoveryChain.stub(@head + 10_000, logs, refuse_from: @last + 1)
      start_indexer()

      assert {:error, :catching_up} == ReadApi.alerts(owner)
    end

    test "another database is not" do
      refute CaughtUp.recent?(Chat.AnotherUnitRepo)
    end
  end

  test "the log says when alerts start and stop waiting", %{live: logs} do
    Logger.put_module_level(Sender, :info)
    on_exit(fn -> Logger.delete_module_level(Sender) end)

    log =
      capture_log(fn ->
        start_supervised!({Sender, channel: Telegram, tick_every: 10})
        Process.sleep(100)
        RecoveryChain.stub(@head, logs)
        start_indexer()

        assert_receive {:telegram, "sendMessage", _}, 2_000
        # Sent by a pass that began waiting; the next one tells that it is over
        Process.sleep(100)
        stop_supervised!(Sender)
      end)

    assert [_, _] = String.split(log, "telegram alerts wait: the index is behind the chain")
    assert log =~ "telegram alerts wait no more"
  end

  # Helpers

  # A secret's adding, its round's start and its cancellation, out of the recorded chain
  defp round_logs do
    logs = for log <- recorded()["logs"], {:ok, event} <- [Abi.decode_log(log)], do: {event, log}
    {%{args: %{id: id}}, cancelled} = Enum.find(logs, &named?(&1, "RecoveryCancelled"))
    of_secret = Enum.filter(logs, fn {event, _log} -> event.args[:id] == id end)

    [first_log(of_secret, "SecretAdded"), first_log(of_secret, "RecoveryInitiated"), cancelled]
  end

  defp first_log(logs, name), do: logs |> Enum.find(&named?(&1, name)) |> elem(1)

  defp named?({event, _log}, name), do: event.name == name

  defp at_block(log, block), do: %{log | "blockNumber" => "0x" <> Integer.to_string(block, 16)}

  defp deliver, do: Delivery.pass(Telegram, TimeKeeper.now_unix())

  defp start_indexer,
    do: start_supervised!({Indexer, rpc_opts: RecoveryChain.rpc_opts(), poll_every: 10})

  # As by an indexer that started before that
  defp caught_up_minutes_ago(minutes) do
    at = System.monotonic_time(:millisecond) - :timer.minutes(minutes)

    CaughtUp.forget(at - 1)
    CaughtUp.mark(Repo, at)
  end

  # Its answer comes after the pass that was running with the RPC as it was
  defp await_running_pass, do: :sys.get_state(Indexer)

  defp wait_until_caught_up!(attempts \\ 200) do
    cond do
      CaughtUp.recent?(Repo) -> :ok
      attempts == 0 -> raise("not caught up: #{inspect(Indexer.status())}")
      true -> Process.sleep(10) && wait_until_caught_up!(attempts - 1)
    end
  end

  defp wait_until_indexed!(reached?, attempts \\ 200) do
    block = Indexer.status().indexed_block

    cond do
      block && reached?.(block) -> :ok
      attempts == 0 -> raise("the index stays at #{inspect(block)}")
      true -> Process.sleep(10) && wait_until_indexed!(reached?, attempts - 1)
    end
  end
end
