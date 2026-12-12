defmodule Chat.Storage.PlanRunnerCrashTest do
  use Chat.Test.PgPairCase, mode: :committed, async: false

  import Chat.Storage.Link, only: [~>: 2]
  import Chat.Test.PulledDriveHelpers, only: [setup_pulled_drive: 1]
  import Support.Rewire

  alias Chat.Storage.Links
  alias Chat.Storage.PlanRunner
  alias ChatSupport.Mocks.Storage.LinkMock

  rewire(Chat.Storage.LinkRunner,
    Link: ChatSupport.Mocks.Storage.LinkMock,
    Links: ChatSupport.Mocks.Storage.LinksMock,
    as: MockLinkRunner
  )

  rewire(Chat.Storage.PlanRunner,
    Link: ChatSupport.Mocks.Storage.LinkMock,
    LinkRunner: MockLinkRunner,
    as: MockPlanRunner
  )

  @moduletag :capture_log

  setup :setup_pulled_drive

  setup do
    on_exit(fn -> :ets.delete_all_objects(Links) end)
  end

  test "replicate to a pulled drive halts the plan", %{unit_a: a, gone: gone} do
    {:ok, runner} = GenServer.start(PlanRunner, plan: [{:replicate, a ~> gone}])
    ref = Process.monitor(runner)

    refute_receive {:DOWN, ^ref, :process, _, _}, 2_000
    assert %{status: {:halted, {:replicate, _}, _}} = PlanRunner.info(runner)
    GenServer.stop(runner)
  end

  test "bootstrap to a pulled drive halts the plan", %{unit_a: a, gone: gone} do
    {:ok, runner} = GenServer.start(PlanRunner, plan: [{:bootstrap, a ~> gone}])
    ref = Process.monitor(runner)

    refute_receive {:DOWN, ^ref, :process, _, _}, 2_000
    assert %{status: {:halted, {:bootstrap, _}, _}} = PlanRunner.info(runner)
    GenServer.stop(runner)
  end

  test "a raising step halts the plan" do
    link = %LinkMock{from: :internal, to: :crash, test: self()}
    {:ok, runner} = GenServer.start(MockPlanRunner, plan: [{:bootstrap, link}, :eject])
    ref = Process.monitor(runner)

    refute_receive {:DOWN, ^ref, :process, _, _}, 1_000
    assert %{status: {:halted, {:bootstrap, _}, _}} = MockPlanRunner.info(runner)
    GenServer.stop(runner)
  end
end
