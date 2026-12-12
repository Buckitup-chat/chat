defmodule CustodianTest do
  use ExUnit.Case, async: false
  import Support.Rewire

  defmodule OfflineMock do
    def online?, do: false
  end

  defmodule DownMock do
    def online?, do: exit({:noproc, {GenServer, :call, [:connectivity, :online?, 5000]}})
  end

  rewire(Custodian, [{Chat.Recovery.Connectivity, OfflineMock}, as: OfflineCustodian])
  rewire(Custodian, [{Chat.Recovery.Connectivity, DownMock}, as: SwitchDownCustodian])

  @ops [:health, :info, :deposit, :release, :holding]

  test "with no node running every operation says it is not endorsed" do
    for op <- @ops do
      assert {:error, :not_running, :not_endorsed} = Custodian.call(op)
    end
  end

  test "with no node running on an offline device every operation says so" do
    for op <- @ops do
      assert {:error, :not_running, :offline} = OfflineCustodian.call(op)
    end
  end

  test "a connectivity switch that is down counts as offline" do
    assert {:error, :not_running, :offline} = SwitchDownCustodian.call(:info)
  end
end
