defmodule Chat.Recovery.NodeTest do
  @moduledoc "Chat as the node's host. Not async: the node, its key and the owner are one per VM."

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryWitnessFixtures
  import Support.Rewire

  alias Chat.Data.Schemas.UserCard
  alias Chat.Data.User
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Recovery.Node
  alias Custodian.Endorsement

  defmodule OfflineMock do
    def online?, do: false
  end

  defmodule DownMock do
    def online?, do: exit({:noproc, {GenServer, :call, [:connectivity, :online?, 5000]}})
  end

  defmodule CardMock do
    def store, do: {:error, "DBConnection.ConnectionError"}
  end

  rewire(Node, [{Chat.Pq.KeyWitnessBot.Card, CardMock}, as: CardlessNode])
  rewire(Node, [{Chat.Recovery.Connectivity, OfflineMock}, as: OfflineNode])
  rewire(Node, [{Chat.Recovery.Connectivity, DownMock}, as: SwitchDownNode])

  setup :allow_node

  test "a draft names the node's own key and chat's deployment, with the URLs to offer" do
    assert {:ok, draft} = Node.call(:draft)
    assert draft.id == Node.KeyStore.id()
    assert draft.chain == "eip155:11155111"
    assert draft.contract == "0x45907bd5636ccece1819fcd6433dec71c78f3bb3"
    # `localhost` is not a name to offer
    assert draft.url_candidates == []
  end

  test "a draft names the bot only once its card is stored" do
    assert nil == User.get_card(KeyWitnessBot.user_hash())
    assert {:error, :not_running, :store_unavailable} == CardlessNode.call(:draft)

    assert {:ok, %{key_witness_bot: %{user_hash: bot_hash}}} = Node.call(:draft)
    assert %UserCard{user_hash: ^bot_hash} = User.get_card(bot_hash)
  end

  test "no node where the configuration does not allow one" do
    for changes <- [%{node: false}, %{chain_id: nil}, %{rpc_url: nil}] do
      configure_node(changes)
      assert {:error, :not_running, :disabled} = Node.call(:draft)
      assert {:error, :not_running, :disabled} = Node.call(:info)
    end
  end

  test "only the owner of the device endorses" do
    owner = create_owner()
    vouch_for_witness(owner)
    {:ok, draft} = Node.call(:draft)

    assert {:error, :refused, :not_owner} =
             Node.call(:endorse, endorsement(create_account("Stranger"), draft))

    assert {:ok, %{status: "endorsed"}} = Node.call(:endorse, endorsement(owner, draft))
    assert Endorsement.in_force?()

    create_owner()
    refute Endorsement.in_force?()
  end

  describe "with an endorsement in force in AdminDB" do
    setup do
      owner = create_owner()
      {:ok, draft} = Node.call(:draft)
      :ok = owner |> endorsement(draft) |> Endorsement.accept()
    end

    test "chat in the vm mode runs the node, its tunnels and the watcher of their vouch" do
      assert [{:node_witness, _, _, :even_offline}, {:node, _, _}, {:tunnels, _, _}] =
               Node.services()
    end

    test "chat as proxy runs neither" do
      configure_node(%{node_mode: :proxy})

      assert Endorsement.in_force?()
      assert [] == Node.services()
    end
  end

  test "a connectivity switch that is down counts as offline" do
    refute OfflineNode.online?()
    refute SwitchDownNode.online?()
    assert Node.online?()
  end
end
