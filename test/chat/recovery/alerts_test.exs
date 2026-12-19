defmodule Chat.Recovery.AlertsTest do
  use ExUnit.Case, async: true

  import Chat.Test.RecoveryAlertFixtures

  alias Chat.Recovery.Alerts
  alias Chat.Recovery.ReadApi.Secret

  @owner "0x" <> String.duplicate("a1", 20)
  @contract "0x45907BD5636CCECE1819FCD6433DEC71C78F3BB3"
  @now 1_800_000_000

  test "an event id is the same string whatever case its values came in" do
    event = %{
      chain_id: 10,
      contract: @contract,
      secret_id: "0xABCD",
      round: 3,
      type: "QUORUM_REACHED"
    }

    assert "10:0x45907bd5636ccece1819fcd6433dec71c78f3bb3:0xabcd:3:QUORUM_REACHED" ==
             Alerts.event_id(event)

    assert Alerts.event_id(event) == Alerts.event_id(%{event | secret_id: "0xabcd"})
  end

  describe "a round alerts only while it is live:" do
    test "voting" do
      assert Alerts.live?(secret([{1, :voting}]), @now)
    end

    test "time lock" do
      assert Alerts.live?(secret([{1, {:quorum, @now + 10, @now + 20}}]), @now)
    end

    test "in the window, until it ends" do
      secret = secret([{1, {:quorum, @now - 10, @now + 10}}])

      assert Alerts.live?(secret, @now)
      assert Alerts.live?(secret, @now + 9)
      refute Alerts.live?(secret, @now + 10)
    end

    test "never after the window, cancelled, revoked or with no round" do
      refute Alerts.live?(secret([{1, {:quorum, @now - 20, @now - 10}}]), @now)
      refute Alerts.live?(secret([{1, :cancelled}]), @now)
      refute Alerts.live?(secret([{1, :voting}, :revoked]), @now)
      refute Alerts.live?(secret([]), @now)
    end
  end

  test "a vote in progress alerts its start, with no times yet" do
    id = secret_id()

    assert [%{type: "RECOVERY_STARTED", round: 2, executeAfter: nil, expiresAt: nil} = alert] =
             [{1, :cancelled}, {2, :voting}]
             |> secret(id)
             |> Alerts.of_secret(10, @contract, @now)

    assert alert.eventId == "10:#{String.downcase(@contract)}:#{id}:2:RECOVERY_STARTED"
    assert alert.contract == String.downcase(@contract)
  end

  test "a time lock alerts both its start and its quorum, with the round's times" do
    alerts =
      [{1, {:quorum, @now + 10, @now + 20}}]
      |> secret()
      |> Alerts.of_secret(10, @contract, @now)

    assert [{"RECOVERY_STARTED", @now + 10, @now + 20}, {"QUORUM_REACHED", @now + 10, @now + 20}] ==
             Enum.map(alerts, &{&1.type, &1.executeAfter, &1.expiresAt})
  end

  test "a round in the window still alerts both, its executeAfter passed" do
    alerts =
      [{1, {:quorum, @now - 10, @now + 10}}]
      |> secret()
      |> Alerts.of_secret(10, @contract, @now)

    assert [{"RECOVERY_STARTED", @now - 10}, {"QUORUM_REACHED", @now - 10}] ==
             Enum.map(alerts, &{&1.type, &1.executeAfter})
  end

  test "a round that is over alerts nothing, however late its events are read" do
    assert [] ==
             [{1, {:quorum, @now - 20, @now - 10}}]
             |> secret()
             |> Alerts.of_secret(10, @contract, @now)
  end

  defp secret(rounds, id \\ secret_id()),
    do: @owner |> secret_events(id, rounds) |> Secret.project()
end
