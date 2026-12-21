defmodule Chat.Recovery.ServicesTest do
  @moduledoc "Not async: the node, its endorsement and the config are one per VM."

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures

  alias Custodian.Endorsement

  setup :allow_node

  setup do
    owner = create_owner()
    {:ok, draft} = Endorsement.draft()
    :ok = owner |> endorsement(draft) |> Endorsement.accept()
  end

  test "chat in the vm mode runs the node and its tunnels" do
    assert [:node, :tunnels] == node_services()
  end

  test "chat as proxy runs neither, with an endorsement in force in AdminDB" do
    configure_node(%{node_mode: :proxy})

    assert Endorsement.in_force?()
    assert [] == node_services()
  end

  defp node_services do
    for {name, _child, _runs?} <- Chat.Application.recovery_services(),
        name in [:node, :tunnels],
        do: name
  end
end
