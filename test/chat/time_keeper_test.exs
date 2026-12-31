defmodule Chat.TimeKeeperTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Chat.TimeKeeper
  alias Chat.TimeKeeper.RealTime

  @moduletag :tmp_dir
  @pt_key {TimeKeeper, :offset}
  @real_time_key {RealTime, :offset}
  @chain_key {TimeKeeper, :chain_time_taken}
  @future_unix 4_000_000_000
  # Ahead, and within the 10 years a time that no network source gave may be
  @client_unix 2_000_000_000

  setup %{tmp_dir: dir} do
    saved_offset = :persistent_term.get(@pt_key, nil)
    path = Path.join(dir, "timekeeper_time")
    Process.put(:persist_path, path)

    on_exit(fn ->
      restore_offset(saved_offset)
      :persistent_term.erase(@real_time_key)
      :persistent_term.erase(@chain_key)
      Application.delete_env(:chat, :set_time)
    end)

    %{
      path: path,
      state: %{offset: TimeKeeper.monotonic_offset(), persist_path: path, persist_timer: nil}
    }
  end

  describe "clock reads" do
    test "now/0 and now_unix/0 follow the stored offset" do
      :persistent_term.put(@pt_key, TimeKeeper.monotonic_offset(@future_unix))

      assert_in_delta @future_unix, TimeKeeper.now_unix(), 1
      assert_in_delta @future_unix, TimeKeeper.now() |> DateTime.to_unix(), 1
      assert_in_delta @future_unix, TimeKeeper.monotonic_to_unix(TimeKeeper.monotonic_offset()), 1
    end

    test "fall back to the system clock without a stored offset" do
      :persistent_term.erase(@pt_key)
      system_unix = DateTime.utc_now() |> DateTime.to_unix()

      assert_in_delta system_unix, TimeKeeper.now_unix(), 1
      assert_in_delta system_unix, TimeKeeper.monotonic_to_unix(TimeKeeper.monotonic_offset()), 1
    end
  end

  describe "update_time on a device without real time" do
    setup :device_without_real_time

    test "moves the offset forward and persists the new time", %{path: path, state: state} do
      {:noreply, updated} = TimeKeeper.handle_cast({:update_time, @client_unix}, state)

      assert_in_delta @client_unix, TimeKeeper.monotonic_to_unix(updated.offset), 1
      assert updated.offset == :persistent_term.get(@pt_key)
      assert "#{@client_unix}" == File.read!(path)
    end

    test "stays monotonic when an older time arrives", %{path: path, state: state} do
      {:noreply, ahead} = TimeKeeper.handle_cast({:update_time, @client_unix}, state)
      {:noreply, after_older} = TimeKeeper.handle_cast({:update_time, @client_unix - 3600}, ahead)

      assert ahead == after_older
      assert "#{@client_unix}" == File.read!(path)
    end

    test "ignores times behind the current clock", %{path: path, state: state} do
      assert {:noreply, ^state} = TimeKeeper.handle_cast({:update_time, 1_000}, state)
      refute File.exists?(path)
    end

    test "takes a time up to the limit and none past it", %{path: path, state: state} do
      limit = RealTime.unverified_limit()

      {:noreply, moved} = TimeKeeper.handle_cast({:update_time, limit}, state)
      assert_in_delta limit, TimeKeeper.monotonic_to_unix(moved.offset), 1

      assert {:noreply, ^moved} = TimeKeeper.handle_cast({:update_time, limit + 60}, moved)
      assert moved.offset == :persistent_term.get(@pt_key)
      assert "#{limit}" == File.read!(path)
    end

    test "logs when the time can't be persisted", %{tmp_dir: dir, state: state} do
      state = %{state | persist_path: Path.join([dir, "missing", "time"])}

      log =
        capture_log(fn -> TimeKeeper.handle_cast({:update_time, @client_unix}, state) end)

      assert log =~ "persist failed"
    end

    test "set_time/1 accepts naive and UTC datetimes from clients" do
      past = ~U[2020-01-01 00:00:00Z]
      before = :sys.get_state(TimeKeeper)

      assert :ok = past |> DateTime.to_naive() |> TimeKeeper.set_time()
      assert :ok = TimeKeeper.set_time(past)
      assert before == :sys.get_state(TimeKeeper)
    end
  end

  describe "update_time on a device that knows real time" do
    setup :device_without_real_time

    setup %{state: state} do
      RealTime.put(TimeKeeper.monotonic_to_unix(state.offset))
    end

    test "ignores a client far ahead", %{path: path, state: state} do
      ten_minutes_ahead = TimeKeeper.monotonic_to_unix(state.offset) + 600

      assert {:noreply, ^state} =
               TimeKeeper.handle_cast({:update_time, ten_minutes_ahead}, state)

      refute File.exists?(path)
    end

    test "lets a client correct a small lag", %{state: state} do
      slightly_ahead = TimeKeeper.monotonic_to_unix(state.offset) + 30

      {:noreply, updated} = TimeKeeper.handle_cast({:update_time, slightly_ahead}, state)

      assert_in_delta slightly_ahead, TimeKeeper.monotonic_to_unix(updated.offset), 1
    end

    test "small pushes don't add up", %{state: state} do
      pushed = Enum.reduce(1..10, state, &push_ahead_by(30, &1, &2))

      assert_in_delta state.offset, pushed.offset, 61
    end

    defp push_ahead_by(seconds, _round, state) do
      ahead = TimeKeeper.monotonic_to_unix(state.offset) + seconds
      {:noreply, updated} = TimeKeeper.handle_cast({:update_time, ahead}, state)
      updated
    end
  end

  describe "network_time on a device without real time" do
    setup :device_without_real_time

    test "NTP moves the clock forward by any size and makes real time known", %{state: state} do
      refute TimeKeeper.synced?()

      updated = take_time(state, :ntp, @future_unix)

      assert_in_delta @future_unix, TimeKeeper.monotonic_to_unix(updated.offset), 1
      assert_in_delta @future_unix, RealTime.unix(), 1
      assert TimeKeeper.synced?()
    end

    test "NTP behind a clock that was pushed ahead stops further pushes, and leaves the clock",
         %{state: state} do
      now = TimeKeeper.monotonic_to_unix(state.offset)
      {:noreply, pushed} = TimeKeeper.handle_cast({:update_time, now + 600}, state)

      assert pushed == take_time(pushed, :ntp, now)
      assert {:noreply, ^pushed} = TimeKeeper.handle_cast({:update_time, now + 1_200}, pushed)
    end

    test "a block moves the clock and counts as synced, but clients can still correct it",
         %{state: state} do
      an_hour_later = TimeKeeper.monotonic_to_unix(state.offset) + 3_600
      updated = take_time(state, :chain, an_hour_later)

      assert_in_delta an_hour_later, TimeKeeper.monotonic_to_unix(updated.offset), 1
      assert TimeKeeper.synced?()
      assert nil == RealTime.unix()

      {:noreply, corrected} =
        TimeKeeper.handle_cast({:update_time, an_hour_later + 7_200}, updated)

      assert_in_delta 7_200, corrected.offset - updated.offset, 1
    end

    test "a block more than a year ahead is ignored and doesn't count", %{state: state} do
      two_years_later = TimeKeeper.monotonic_to_unix(state.offset) + 2 * 366 * 86_400

      assert capture_log(fn -> assert state == take_time(state, :chain, two_years_later) end) =~
               "block time ignored"

      refute TimeKeeper.synced?()
    end

    test "an old block never holds back the NTP time", %{state: state} do
      synced = take_time(state, :ntp, @future_unix)

      assert synced == take_time(synced, :chain, @future_unix - 86_400)
    end

    test "of two answers the bigger one wins, a block within what a client may add",
         %{state: state} do
      synced = take_time(state, :ntp, @future_unix)

      assert_in_delta 20, take_time(synced, :chain, @future_unix + 20).offset - synced.offset, 1
      assert synced == take_time(synced, :chain, @future_unix + 600)
    end

    defp take_time(state, source, unix) do
      {:noreply, updated} = TimeKeeper.handle_cast({:network_time, source, unix}, state)
      updated
    end
  end

  test "synced?/0 is true where the OS keeps the clock", do: assert(TimeKeeper.synced?())

  describe "update_time where the OS keeps the clock" do
    test "ignores a client far ahead", %{state: state} do
      ten_minutes_ahead = System.os_time(:second) + 600

      assert {:noreply, ^state} =
               TimeKeeper.handle_cast({:update_time, ten_minutes_ahead}, state)
    end

    test "lets a client bring a lagging clock up to the OS clock", %{state: state} do
      now = System.os_time(:second)
      lagging = %{state | offset: TimeKeeper.monotonic_offset(now - 600)}

      {:noreply, updated} = TimeKeeper.handle_cast({:update_time, now}, lagging)

      assert_in_delta now, TimeKeeper.monotonic_to_unix(updated.offset), 1
    end
  end

  describe "process" do
    test "init/1 starts from the NTP time, even when the system clock is ahead" do
      Application.put_env(:chat, :set_time, true)
      an_hour_ago = System.os_time(:second) - 3600
      RealTime.put(an_hour_ago)

      {:ok, state} = TimeKeeper.init([])
      Process.cancel_timer(state.persist_timer)

      assert_in_delta an_hour_ago, TimeKeeper.now_unix(), 1
    end

    test "init/1 seeds the offset from the system clock" do
      {:ok, state} = TimeKeeper.init([])
      Process.cancel_timer(state.persist_timer)

      assert_in_delta DateTime.utc_now() |> DateTime.to_unix(), TimeKeeper.now_unix(), 1
      assert state.offset == :persistent_term.get(@pt_key)
      assert "priv/timekeeper_time" == state.persist_path
    end

    test "persists the current time periodically", %{path: path, state: state} do
      {:noreply, %{persist_timer: timer}} = TimeKeeper.handle_info(:persist, state)
      Process.cancel_timer(timer)

      assert_in_delta TimeKeeper.monotonic_to_unix(state.offset),
                      path |> File.read!() |> String.to_integer(),
                      1
    end

    test "ignores unknown messages", %{state: state} do
      assert {:noreply, ^state} = TimeKeeper.handle_info(:unknown, state)
    end
  end

  defp device_without_real_time(_context) do
    Application.put_env(:chat, :set_time, true)
    :persistent_term.erase(@real_time_key)
    :persistent_term.erase(@chain_key)
    :ok
  end

  defp restore_offset(nil), do: :persistent_term.erase(@pt_key)
  defp restore_offset(offset), do: :persistent_term.put(@pt_key, offset)
end
