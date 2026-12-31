defmodule Chat.TimeKeeper.NetworkTimeTest do
  @moduledoc "With the app's own `TimeKeeper`. Not async: the clock and the config are global"

  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Support.RetryHelper, only: [retry_until: 2]

  alias Chat.Recovery.Config
  alias Chat.Recovery.Connectivity
  alias Chat.TimeKeeper
  alias Chat.TimeKeeper.NetworkTime
  alias Chat.TimeKeeper.RealTime

  @moduletag :tmp_dir
  @moduletag :capture_log
  @switch __MODULE__.Switch
  @global_keys [{TimeKeeper, :offset}, {RealTime, :offset}, {TimeKeeper, :chain_time_taken}]

  setup {Req.Test, :set_req_test_to_shared}

  setup %{tmp_dir: dir} do
    clock = :sys.get_state(TimeKeeper)
    config = :persistent_term.get(Config)

    on_exit(fn ->
      Enum.each(@global_keys, &:persistent_term.erase/1)
      :persistent_term.put({TimeKeeper, :offset}, clock.offset)

      :sys.replace_state(
        TimeKeeper,
        &%{&1 | offset: clock.offset, persist_path: clock.persist_path}
      )

      :persistent_term.put(Config, config)
      Application.delete_env(:chat, :set_time)
    end)

    Application.put_env(:chat, :set_time, true)
    :persistent_term.erase({RealTime, :offset})
    :sys.replace_state(TimeKeeper, &%{&1 | persist_path: Path.join(dir, "time")})
    configure_rpc(nil)

    %{later: TimeKeeper.now_unix() + 86_400}
  end

  test "a device that booted offline has the network's time once it is online", %{later: later} do
    start_supervised!({Connectivity.Supervisor, switch_opts(fn -> {:ok, later} end)})
    refute TimeKeeper.synced?()

    say_internet(true)

    retry_until(1_000, fn -> assert TimeKeeper.synced?() end)
    assert_in_delta later, TimeKeeper.now_unix(), 2
  end

  test "the bigger time wins when both answer", %{later: later} do
    configure_rpc("http://rpc.test")
    stub_block(later + 30)
    ask_once(fn -> {:ok, later} end)

    assert_in_delta later + 30, TimeKeeper.now_unix(), 2
    assert_in_delta later, RealTime.unix(), 2
  end

  test "the block's time is used while NTP fails, and is not taken for real time",
       %{later: later} do
    configure_rpc("http://rpc.test")
    stub_block(later)
    ask_once(fn -> :error end)

    assert_in_delta later, TimeKeeper.now_unix(), 2
    assert TimeKeeper.synced?()
    assert nil == RealTime.unix()
  end

  test "an NTP answer older than the build is no answer" do
    ask_once(fn -> {:ok, 1_000_000_000} end)

    refute TimeKeeper.synced?()
  end

  test "sources that stay silent leave the clock alone and are logged once each" do
    configure_rpc("http://rpc.test")
    Req.Test.stub(__MODULE__, &Req.Test.transport_error(&1, :econnrefused))
    offset = TimeKeeper.monotonic_offset()

    log =
      capture_log(fn ->
        start_asking(fn -> :error end, retry_after: 5)
        for _ <- 1..3, do: assert_receive(:ntp_asked, 1_000)
        stop_supervised!(NetworkTime)
      end)

    assert offset == TimeKeeper.monotonic_offset()
    refute TimeKeeper.synced?()
    assert [_, _] = String.split(log, "ntp gives no usable time")
    assert [_, _] = String.split(log, "chain gives no usable time")
  end

  test "asks again soon while NTP is silent, and periodically once it answers", %{later: later} do
    start_asking(fn -> :error end, retry_after: 5, refresh_every: 60_000)
    for _ <- 1..3, do: assert_receive(:ntp_asked, 1_000)
    stop_supervised!(NetworkTime)
    flush_asked()

    start_asking(fn -> {:ok, later} end, retry_after: 5, refresh_every: 60_000)
    assert_receive :ntp_asked, 1_000
    refute_receive :ntp_asked, 100
  end

  test "a server is left to its OS clock" do
    Application.delete_env(:chat, :set_time)
    {_id, _child_spec, runs?} = NetworkTime.service()

    refute runs?.()
  end

  # Helpers

  defp switch_opts(try_ntp) do
    {id, _child_spec, runs?} = NetworkTime.service()

    [
      name: @switch,
      always_online: false,
      online_after: 1,
      services: [{id, fn -> {NetworkTime, try_ntp: try_ntp} end, runs?}]
    ]
  end

  defp say_internet(up?) do
    # The switch subscribes in its init, so it hears this
    Phoenix.PubSub.broadcast(
      Chat.PubSub,
      Application.fetch_env!(:chat, :topic_from_platform),
      {:platform_response, {:internet, up?}}
    )
  end

  # Returns once `TimeKeeper` has taken the answers of the first round
  defp ask_once(try_ntp) do
    pid = start_asking(try_ntp, retry_after: 60_000)
    :sys.get_state(pid)
    :sys.get_state(TimeKeeper)
  end

  defp start_asking(try_ntp, opts) do
    test = self()

    ask = fn ->
      send(test, :ntp_asked)
      try_ntp.()
    end

    start_supervised!(
      {NetworkTime, [try_ntp: ask, rpc_opts: [plug: {Req.Test, __MODULE__}]] ++ opts}
    )
  end

  defp flush_asked do
    receive do
      :ntp_asked -> flush_asked()
    after
      0 -> :ok
    end
  end

  defp stub_block(unix) do
    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{result: %{timestamp: "0x" <> Integer.to_string(unix, 16)}})
    end)
  end

  defp configure_rpc(url) do
    Config
    |> :persistent_term.get()
    |> Map.put(:rpc_url, url)
    |> then(&:persistent_term.put(Config, &1))
  end
end
