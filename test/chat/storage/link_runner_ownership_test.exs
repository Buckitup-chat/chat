defmodule Chat.Storage.LinkRunnerOwnershipTest do
  use Chat.Test.PgPairCase, mode: :committed, async: false

  import Chat.Storage.Link, only: [~>: 2]
  import Chat.Test.PulledDriveHelpers, only: [setup_pulled_drive: 1]

  alias Chat.Storage.LinkRunner
  alias Chat.Storage.Links
  alias Chat.Storage.Unit

  @moduletag :capture_log

  setup :setup_pulled_drive

  setup do
    on_exit(fn -> :ets.delete_all_objects(Links) end)
  end

  test "a stale runner stopping leaves a newer runner's link replicating" do
    link = Unit.usb("sdx", :cargo) ~> Unit.usb("sdy", :onliners)
    old = start_supervised!({LinkRunner, link: link}, id: :old)
    new = start_supervised!({LinkRunner, link: link}, id: :new)
    assert :ok = LinkRunner.replicate(new)

    stop_supervised!(:old)

    refute Process.alive?(old)
    assert Process.alive?(new)
    assert :replicating == Links.status(link)
  end

  test "a crashed replicate is reported as an error", %{unit_a: a, gone: gone} do
    {:ok, runner} = GenServer.start(LinkRunner, link: a ~> gone)
    ref = Process.monitor(runner)

    catch_exit(LinkRunner.replicate(runner))
    assert_receive {:DOWN, ^ref, :process, _, _}, 2_000

    assert {:error, _} = Links.status(a ~> gone)
  end
end
