defmodule CustodianTest do
  use ExUnit.Case, async: false
  import Chat.Test.RecoveryNodeFixtures
  import Support.Rewire

  defmodule OfflineMock do
    def online?, do: false
  end

  defmodule DownMock do
    def online?, do: exit({:noproc, {GenServer, :call, [:connectivity, :online?, 5000]}})
  end

  rewire(Custodian.Local, [{Chat.Recovery.Connectivity, OfflineMock}, as: OfflineNode])
  rewire(Custodian.Local, [{Chat.Recovery.Connectivity, DownMock}, as: SwitchDownNode])

  @ops [:health, :info, :deposit, :release, :holding]

  setup :allow_node

  test "with no node running every operation says it is not endorsed" do
    for op <- @ops -- [:info] do
      assert {:error, :not_running, :not_endorsed} = Custodian.call(op)
    end

    assert {:ok, %{reason: :not_endorsed, operator_sig: nil}} = Custodian.call(:info)
  end

  test "where a node is not allowed every operation says so" do
    configure_node(%{node: false})

    for op <- [:draft, :endorse | @ops] do
      assert {:error, :not_running, :disabled} = Custodian.call(op)
    end
  end

  test "with no node running on an offline device every operation says so" do
    for op <- @ops do
      assert {:error, :not_running, :offline} = OfflineNode.call(op, %{})
    end
  end

  test "a connectivity switch that is down counts as offline" do
    assert {:error, :not_running, :offline} = SwitchDownNode.call(:info, %{})
  end
end
