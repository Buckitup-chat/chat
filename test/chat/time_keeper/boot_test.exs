defmodule Chat.TimeKeeper.BootTest do
  @moduledoc "Which time `TimeKeeper` starts from. Not async: the clock is global"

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
  # Ahead, and within the 10 years a time that no network source gave may be
  @client_unix 2_000_000_000
  @client_date_string "2033-05-18 03:33:20"
  # One second past the last one `DateTime` takes
  @unreadable_unix 253_402_300_800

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

  defmodule NtpBeforeBuild do
    def persist_path, do: Process.get(:persist_path)
    def try_ntp, do: {:ok, 1_000_000_000}
    def read_persisted_time(_path), do: nil
  end

  defmodule DateOk do
    def cmd("date", ["-u", "-s", time]), do: {send(self(), {:date_set, time}), 0}
  end

  defmodule DateFails do
    def cmd("date", _args), do: {"date: cannot set date: Operation not permitted\n", 1}
  end

  rewire(Chat.TimeKeeper.SystemClock, System: DateOk, as: ClockSet)
  rewire(Chat.TimeKeeper.SystemClock, System: DateFails, as: ClockFails)

  setup %{tmp_dir: dir} do
    saved_offset = :persistent_term.get(@pt_key)
    path = Path.join(dir, "timekeeper_time")
    Process.put(:persist_path, path)
    :persistent_term.erase(@real_time_key)

    on_exit(fn ->
      :persistent_term.put(@pt_key, saved_offset)
      :persistent_term.erase(@real_time_key)
      Application.delete_env(:chat, :set_time)
    end)

    %{path: path}
  end

  describe "set_initial_system_time/0" do
    test "leaves the OS clock alone unless allowed" do
      assert :ok = rewire(TimeKeeper, Source: NtpOk).set_initial_system_time()
    end

    test "sets the OS clock when allowed" do
      with_set_time(fn ->
        assert :ok =
                 rewire(TimeKeeper, Source: NtpOk, SystemClock: ClockSet).set_initial_system_time()
      end)

      assert_received {:date_set, @future_date_string}
    end

    test "NTP makes real time known, the fallbacks don't", %{path: path} do
      Application.put_env(:chat, :set_time, true)
      File.write!(path, "#{@client_unix}")

      rewire(TimeKeeper, Source: NtpDown, SystemClock: ClockSet).set_initial_system_time()
      assert nil == RealTime.unix()

      rewire(TimeKeeper, Source: NtpOk, SystemClock: ClockSet).set_initial_system_time()
      assert_in_delta @future_unix, RealTime.unix(), 1
    end

    test "an NTP answer older than the build is ignored" do
      Application.put_env(:chat, :set_time, true)
      keeper = rewire(TimeKeeper, Source: NtpBeforeBuild, SystemClock: ClockSet)

      log = capture_log(fn -> keeper.set_initial_system_time() end)
      {:ok, state} = TimeKeeper.init([])
      Process.cancel_timer(state.persist_timer)

      assert log =~ "NTP time ignored"
      assert nil == RealTime.unix()
      assert_in_delta System.os_time(:second), TimeKeeper.now_unix(), 1
    end

    test "reports a failing OS clock" do
      log =
        capture_log(fn ->
          with_set_time(fn ->
            assert :error =
                     rewire(TimeKeeper, Source: NtpOk, SystemClock: ClockFails).set_initial_system_time()
          end)
        end)

      assert log =~ "can't set system clock to '#{@future_date_string}': 1"
    end

    test "falls back to the persisted time without NTP", %{path: path} do
      File.write!(path, "#{@client_unix}")

      with_set_time(fn ->
        assert :ok =
                 rewire(TimeKeeper, Source: NtpDown, SystemClock: ClockSet).set_initial_system_time()
      end)

      assert_received {:date_set, @client_date_string}
    end

    test "a persisted time past the limit, or none at all, is ignored", %{path: path} do
      for unix <- [RealTime.unverified_limit() + 60, @unreadable_unix] do
        File.write!(path, "#{unix}")

        with_set_time(fn ->
          assert :ok =
                   rewire(TimeKeeper, Source: NtpDown, SystemClock: ClockSet).set_initial_system_time()
        end)

        refute_received {:date_set, _}
      end
    end

    test "falls back to local file times without NTP or persisted time" do
      with_set_time(fn ->
        assert :ok =
                 rewire(TimeKeeper, Source: NtpDown, SystemClock: ClockSet).set_initial_system_time()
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
end
