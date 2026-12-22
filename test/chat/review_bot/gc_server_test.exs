defmodule Chat.ReviewBot.GcServerTest do
  use ExUnit.Case, async: false
  import Support.Rewire

  @now 1_700_000_000
  @tombstone_grace div(:timer.hours(24 * 3 * 7), 1000)

  defmodule FakeTimeKeeper do
    def now_unix, do: 1_700_000_000
  end

  defmodule FakeReviewWriteToken do
    def hard_delete_old_tombstones(threshold_ts) do
      send(:gc_server_test, {:hard_deleted, threshold_ts})
      {0, nil}
    end

    def pending_expired_tokens(origin_hash, threshold_ts) do
      send(:gc_server_test, {:queried_pending, origin_hash, threshold_ts})
      []
    end
  end

  defmodule FakeOriginSetting do
    def get_review_token_ttl_days(_), do: 7
  end

  defmodule FakeGC do
    def soft_delete_tokens(tokens, bot_hash) do
      send(:gc_server_test, {:gc_ran, bot_hash, length(tokens)})
    end
  end

  defmodule FakeWorker do
    def info("u_bot_gone"), do: exit(:noproc)
    def info(_bot_hash), do: %{origin_hash: "u_origin"}
  end

  defmodule FakeRunner do
    def ensure_live("u_bot_deleted"), do: {:error, :bot_deleted}
    def ensure_live(_bot_hash), do: :ok
  end

  setup do
    Process.register(self(), :gc_server_test)

    on_exit(fn ->
      try do
        Process.unregister(:gc_server_test)
      rescue
        _ -> :ok
      end
    end)

    :ok
  end

  test "calls hard_delete_old_tombstones with correct threshold on :clean" do
    server =
      rewire(Chat.ReviewBot.GcServer,
        TimeKeeper: FakeTimeKeeper,
        ReviewWriteToken: FakeReviewWriteToken
      )

    {:ok, pid} = server.start_link([])
    send(pid, :clean)

    expected_threshold = @now - @tombstone_grace
    assert_receive {:hard_deleted, ^expected_threshold}, 500

    GenServer.stop(pid)
  end

  # A soft-deleted bot is stopped, not collected; one stopped meanwhile is skipped
  test "runs GC for the live registered bots on :gc_tick" do
    start_supervised!({Registry, keys: :unique, name: Chat.ReviewBot.Registry})

    for bot <- ~w(u_bot1 u_bot_deleted u_bot_gone),
        do: Registry.register(Chat.ReviewBot.Registry, bot, nil)

    server =
      rewire(Chat.ReviewBot.GcServer,
        TimeKeeper: FakeTimeKeeper,
        ReviewWriteToken: FakeReviewWriteToken,
        OriginSetting: FakeOriginSetting,
        GarbageCollector: FakeGC,
        Worker: FakeWorker,
        Runner: FakeRunner
      )

    {:ok, pid} = server.start_link([])
    send(pid, :gc_tick)

    assert_receive {:queried_pending, "u_origin", _threshold}, 500
    assert_receive {:gc_ran, "u_bot1", 0}, 500
    refute_receive {:gc_ran, _other, _}, 100
    assert Process.alive?(pid)

    GenServer.stop(pid)
  end
end
