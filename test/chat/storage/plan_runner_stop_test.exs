defmodule Chat.Storage.PlanRunnerStopTest do
  use ExUnit.Case, async: false

  import Support.Rewire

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

  test "stopping a plan mid-bootstrap returns promptly" do
    {plan, bootstrap} = start_plan_in_bootstrap(:main)

    stopper = Task.async(fn -> GenServer.stop(plan, :normal, :infinity) end)
    result = Task.yield(stopper, 2_000)
    release(bootstrap, stopper)

    assert {:ok, :ok} == result
  end

  test "stopping a plan mid-bootstrap stops its link right away" do
    {plan, bootstrap} = start_plan_in_bootstrap(:backup)

    stopper = Task.async(fn -> GenServer.stop(plan, :normal, :infinity) end)
    stopped? = link_stopped_within?({:internal, :backup}, 2_000)
    release(bootstrap, stopper)

    assert stopped?
  end

  defp start_plan_in_bootstrap(to) do
    link = %LinkMock{from: :internal, to: to, test: self()}
    {:ok, plan} = GenServer.start(MockPlanRunner, plan: [{:bootstrap, link}])
    assert_receive {:bootstrap_started, bootstrap}, 2_000

    {plan, bootstrap}
  end

  defp link_stopped_within?(id, timeout) do
    receive do
      {:link_stopped, ^id} -> true
    after
      timeout -> false
    end
  end

  # Unblock the bootstrap so a failing run does not leak blocked processes
  defp release(bootstrap, stopper) do
    send(bootstrap, :release)
    Task.await(stopper, 5_000)
  end
end
