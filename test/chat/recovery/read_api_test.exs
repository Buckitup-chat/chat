defmodule Chat.Recovery.ReadApiTest do
  @moduledoc "Not async: the recovery config is one per VM."

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryReadApiFixtures
  import Support.Rewire

  alias Chat.Recovery.ReadApi
  alias Chat.Test.RecoveryChain

  defmodule DbDown do
    def repo, do: __MODULE__
    def query!(_sql), do: raise(DBConnection.ConnectionError, "down")
  end

  rewire(Chat.Recovery.ReadApi, [{Chat.Db, DbDown}, as: ReadApiWithoutDb])

  setup do
    configure_chain()
  end

  describe "the index of another deployment is not served:" do
    test "another chain" do
      index_chain()
      configure_chain(%{chain_id: 11_155_111})

      assert_serves_nothing()
    end

    test "other contracts on the same chain" do
      index_chain()
      other = "0x" <> String.duplicate("9c", 20)
      configure_chain(%{secret_recovery_address: other, key_registry_address: other})

      assert_serves_nothing()
    end
  end

  test "contract addresses may be configured in checksum form" do
    index_chain()

    configure_chain(%{
      secret_recovery_address: "0x45907Bd5636CCECE1819Fcd6433DEC71C78F3BB3",
      key_registry_address: "0x8364C4550CA2171A9BB2277B74C8B73AE2EBF21C"
    })

    assert {:ok, [_ | _]} = ReadApi.events([])
  end

  test "a share the RPC fails to give is told apart from one that is not there" do
    for {answer, reason} <- [
          {%{"error" => %{"code" => -32_005, "message" => "rate limited"}}, :unreachable},
          {%{"error" => %{"code" => -32_000, "message" => "execution reverted"}}, :not_found},
          {%{"error" => %{"code" => -32_000, "message" => nil}}, :unreachable},
          {%{"result" => "0x"}, :bad_answer},
          {%{"result" => nil}, :unreachable}
        ] do
      RecoveryChain.stub_answers(fn _ -> answer end)

      assert {:error, reason} ==
               ReadApi.share(some_id(), some_address(), RecoveryChain.rpc_opts())
    end
  end

  test "health answers without a database" do
    assert %{
             status: "degraded",
             db: %{ok: false, state: "disconnected"},
             indexing: false,
             indexed_block: nil,
             head_block: nil
           } = ReadApiWithoutDb.health()
  end

  # Helpers

  defp assert_serves_nothing do
    %{"args" => %{"id" => id, "owner" => owner}} = added_event()

    assert {:ok, []} == ReadApi.events([])
    assert {:ok, []} == ReadApi.secrets(owner)
    assert {:ok, []} == ReadApi.guardians(id)
    assert {:error, :not_found} == ReadApi.secret(id)
    assert {:error, :not_found} == ReadApi.round_state(id)
    assert {:ok, %{canDecrypt: false}} == ReadApi.can_decrypt(id, owner)
    assert {:error, :not_found} == ReadApi.meta_address(owner, "0")
  end

  defp added_event do
    [%{"body" => events}] = responses(~r"^/events\?limit=500$")
    Enum.find(events, &(&1["name"] == "SecretAdded" and &1["args"]["label"] == "voting"))
  end

  defp some_id, do: added_event()["args"]["id"]
  defp some_address, do: added_event()["args"]["owner"]
end
