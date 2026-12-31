defmodule Chat.TimeKeeperTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Support.Rewire

  alias Chat.TimeKeeper
  alias Chat.TimeKeeper.RealTime

  @moduletag :tmp_dir
  @pt_key {TimeKeeper, :offset}
  @real_time_key {RealTime, :offset}
  @future_unix 4_000_000_000
  @future_date_string "2096-10-02 07:06:40"

  defmodule NtpOk do
    def persist_path, do: Process.get(:persist_path)
    def try_ntp, do: {:ok, 4_000_000_000}
    def read_persisted_time(_path), do: nil
  end

  defmodule NtpDown do
    def persist_path, do: Process.get(:persist_path)
    def try_ntp, do: :error
    defdelegate read_persisted_time(path), to: Chat.TimeKeeper.Source
  end

  defmodule DateOk do
    def cmd("date", ["-u", "-s", time]), do: {send(self(), {:date_set, time}), 0}
    defdelegate monotonic_time(unit), to: System
    defdelegate os_time(unit), to: System
  end

  defmodule DateFails do
    def cmd("date", _args), do: {"date: cannot set date: Operation not permitted\n", 1}
    defdelegate monotonic_time(unit), to: System
    defdelegate os_time(unit), to: System
  end

  setup %{tmp_dir: dir} do
    saved_offset = :persistent_term.get(@pt_key, nil)
    path = Path.join(dir, "timekeeper_time")
    Process.put(:persist_path, path)

    on_exit(fn ->
      restore_offset(saved_offset)
      :persistent_term.erase(@real_time_key)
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
      {:noreply, updated} = TimeKeeper.handle_cast({:update_time, @future_unix}, state)

      assert_in_delta @future_unix, TimeKeeper.monotonic_to_unix(updated.offset), 1
      assert updated.offset == :persistent_term.get(@pt_key)
      assert "#{@future_unix}" == File.read!(path)
    end

    test "stays monotonic when an older time arrives", %{path: path, state: state} do
      {:noreply, ahead} = TimeKeeper.handle_cast({:update_time, @future_unix}, state)
      {:noreply, after_older} = TimeKeeper.handle_cast({:update_time, @future_unix - 3600}, ahead)

      assert ahead == after_older
      assert "#{@future_unix}" == File.read!(path)
    end

    test "ignores times behind the current clock", %{path: path, state: state} do
      assert {:noreply, ^state} = TimeKeeper.handle_cast({:update_time, 1_000}, state)
      refute File.exists?(path)
    end

    test "logs when the time can't be persisted", %{tmp_dir: dir, state: state} do
      state = %{state | persist_path: Path.join([dir, "missing", "time"])}

      log =
        capture_log(fn -> TimeKeeper.handle_cast({:update_time, @future_unix}, state) end)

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

  describe "set_initial_system_time/0" do
    test "leaves the OS clock alone unless allowed" do
      assert :ok = rewire(TimeKeeper, Source: NtpOk).set_initial_system_time()
    end

    test "sets the OS clock when allowed" do
      with_set_time(fn ->
        assert :ok = rewire(TimeKeeper, Source: NtpOk, System: DateOk).set_initial_system_time()
      end)

      assert_received {:date_set, @future_date_string}
    end

    test "NTP makes real time known, the fallbacks don't", %{path: path} = ctx do
      device_without_real_time(ctx)
      File.write!(path, "#{@future_unix}")

      rewire(TimeKeeper, Source: NtpDown, System: DateOk).set_initial_system_time()
      assert nil == RealTime.unix()

      rewire(TimeKeeper, Source: NtpOk, System: DateOk).set_initial_system_time()
      assert_in_delta @future_unix, RealTime.unix(), 1
    end

    test "reports a failing OS clock" do
      log =
        capture_log(fn ->
          with_set_time(fn ->
            assert :error =
                     rewire(TimeKeeper, Source: NtpOk, System: DateFails).set_initial_system_time()
          end)
        end)

      assert log =~ "can't set system clock to '#{@future_date_string}': 1"
    end

    test "falls back to the persisted time without NTP", %{path: path} do
      File.write!(path, "#{@future_unix}")

      with_set_time(fn ->
        assert :ok = rewire(TimeKeeper, Source: NtpDown, System: DateOk).set_initial_system_time()
      end)

      assert_received {:date_set, @future_date_string}
    end

    test "falls back to local file times without NTP or persisted time" do
      with_set_time(fn ->
        assert :ok = rewire(TimeKeeper, Source: NtpDown, System: DateOk).set_initial_system_time()
      end)

      refute_received {:date_set, _}
    end
  end

  defp with_set_time(fun) do
    Application.put_env(:chat, :set_time, true)
    fun.()
  after
    Application.delete_env(:chat, :set_time)
  end

  test "best_local_time/0 trusts the newest persist file timestamp", %{path: path} do
    File.touch!(path, @future_unix)

    assert DateTime.from_unix!(@future_unix) ==
             rewire(TimeKeeper, Source: NtpDown).best_local_time()
  end

  defp device_without_real_time(_context) do
    Application.put_env(:chat, :set_time, true)
    :persistent_term.erase(@real_time_key)
    :ok
  end

  defp restore_offset(nil), do: :persistent_term.erase(@pt_key)
  defp restore_offset(offset), do: :persistent_term.put(@pt_key, offset)
end
