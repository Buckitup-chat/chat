defmodule Chat.Recovery.ReadApiTest do
  @moduledoc "Not async: the recovery config is one per VM."

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryReadApiFixtures
  import Support.Rewire

  alias Chat.Recovery.Indexer.Store
  alias Chat.Recovery.ReadApi
  alias Chat.Repo
  alias Chat.Test.RecoveryChain

  defmodule DbDown do
    def repo, do: __MODULE__
    def query!(_sql), do: raise(DBConnection.ConnectionError, "down")
  end

  rewire(Chat.Recovery.ReadApi, [{Chat.Db, DbDown}, as: ReadApiWithoutDb])

  setup do
    configure_chain()
  end

  describe "without an index of this deployment nothing is said about secrets:" do
    test "nothing was indexed" do
      assert [{:error, :not_indexed}] == different_answers()
    end

    test "only the head was seen" do
      Store.saw_head(Repo, deployment(), 1_000)

      assert [{:error, :not_indexed}] == different_answers()
    end

    test "another chain" do
      index_chain()
      configure_chain(%{chain_id: 11_155_111})

      assert [{:error, :not_indexed}] == different_answers()
    end

    test "other contracts on the same chain" do
      index_chain()
      other = "0x" <> String.duplicate("9c", 20)
      configure_chain(%{secret_recovery_address: other, key_registry_address: other})

      assert [{:error, :not_indexed}] == different_answers()
    end
  end

  test "what is indexed stays served when START_BLOCK is changed or removed" do
    index_chain()

    for start_block <- [deployment().start_block + 1, nil] do
      configure_chain(%{start_block: start_block})

      assert {:ok, %{}} = ReadApi.secret(some_id())
      assert {:ok, [_ | _]} = ReadApi.events([])
    end
  end

  test "events that a reorg gave another log index are listed once" do
    logs = recorded()["logs"]
    index_chain(logs ++ Enum.map(logs, &moved/1))

    %{"args" => %{"id" => id, "owner" => owner}} = added_event()
    [%{"body" => secrets}] = responses(~r"^/secrets\?owner=#{owner}$")
    [%{"body" => guardians}] = responses(~r"^/secrets/#{id}/guardians$")

    assert {:ok, listed} = ReadApi.secrets(owner)
    assert Enum.map(secrets, & &1["id"]) == Enum.map(listed, & &1.id)

    assert {:ok, listed} = ReadApi.guardians(id)
    assert Enum.map(guardians, & &1["shareHash"]) == Enum.map(listed, & &1.shareHash)
  end

  defp moved(%{"logIndex" => "0x" <> index} = log),
    do: %{log | "logIndex" => "0x1" <> String.pad_leading(index, 3, "0")}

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
          {%{"error" => %{"code" => -32_000, "message" => nil}}, :unreachable},
          {%{"result" => "0x"}, :bad_answer},
          {%{"result" => nil}, :unreachable}
        ] do
      RecoveryChain.stub_answers(fn _ -> answer end)

      assert {:error, reason} ==
               ReadApi.share(some_id(), some_address(), RecoveryChain.rpc_opts())
    end
  end

  test "only the contract's own error says that a secret does not exist" do
    unknown = "0x9a117e98"
    other = "0x08c379a0"

    for {code, message, data, reason} <- [
          {3, "execution reverted", unknown, :not_found},
          {-32_015, "VM execution error.", "Reverted " <> unknown, :not_found},
          {3, "execution reverted", other, :bad_answer},
          {-32_000, "failed", "Reverted " <> other, :bad_answer},
          {-32_000, "execution reverted", nil, :bad_answer},
          {-32_015, "VM execution error.", "Reverted 0x", :bad_answer},
          {3, "failed", nil, :bad_answer},
          {-32_005, "rate limited", %{"see" => "docs"}, :unreachable}
        ] do
      error = %{"code" => code, "message" => message, "data" => data}
      RecoveryChain.stub_answers(fn _ -> %{"error" => error} end)

      assert {error, {:error, reason}} ==
               {error, ReadApi.share(some_id(), some_address(), RecoveryChain.rpc_opts())}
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

  # Of all that is read from the index
  defp different_answers do
    %{"args" => %{"id" => id, "owner" => owner}} = added_event()

    [
      ReadApi.events([]),
      ReadApi.secrets(owner),
      ReadApi.guardians(id),
      ReadApi.secret(id),
      ReadApi.round_state(id),
      ReadApi.can_decrypt(id, owner),
      ReadApi.meta_address(owner, "0")
    ]
    |> Enum.uniq()
  end

  defp added_event do
    [%{"body" => events}] = responses(~r"^/events\?limit=500$")
    Enum.find(events, &(&1["name"] == "SecretAdded" and &1["args"]["label"] == "voting"))
  end

  defp some_id, do: added_event()["args"]["id"]
  defp some_address, do: added_event()["args"]["owner"]
end
