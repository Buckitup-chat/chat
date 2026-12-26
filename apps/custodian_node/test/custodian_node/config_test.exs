defmodule CustodianNode.ConfigTest do
  use ExUnit.Case, async: true

  alias CustodianNode.Config

  @owner "u_" <> String.duplicate("ab", 64)
  @contract "0x45907bD5636CCECE1819fCd6433DEC71C78F3BB3"
  @env %{
    "CHAIN_ID" => "11155111",
    "RPC_URL" => "https://rpc.example",
    "SECRET_RECOVERY_ADDRESS" => @contract,
    "RECOVERY_NODE_OWNER" => @owner,
    "RECOVERY_NODE_DIR" => "/var/lib/recovery-node"
  }

  test "reads the node's variables" do
    assert %{
             deployment: %{
               chain_id: 11_155_111,
               rpc_url: "https://rpc.example",
               contract: @contract
             },
             owner: @owner,
             dir: "/var/lib/recovery-node",
             port: 4401
           } == Config.read!(@env)

    assert %{port: 5001} = @env |> Map.put("RECOVERY_NODE_PORT", " 5001 ") |> Config.read!()
    assert %{port: 4401} = @env |> Map.put("RECOVERY_NODE_PORT", "") |> Config.read!()
  end

  test "a missing or an empty variable fails the boot with its name" do
    for name <- Map.keys(@env), env <- [Map.delete(@env, name), Map.put(@env, name, " ")] do
      assert_raise ArgumentError, "#{name} must be set", fn -> Config.read!(env) end
    end
  end

  test "a malformed variable fails the boot with its name" do
    for {name, value} <- [
          {"CHAIN_ID", "0"},
          {"RPC_URL", "wss://rpc.example"},
          {"RPC_URL", "https://"},
          {"SECRET_RECOVERY_ADDRESS", "0x12"},
          {"RECOVERY_NODE_OWNER", String.upcase(@owner)},
          {"RECOVERY_NODE_PORT", "65536"},
          {"RECOVERY_NODE_PORT", "44a"}
        ] do
      assert_raise ArgumentError, ~r/^#{name} must be (an|0x|u_) /, fn ->
        @env |> Map.put(name, value) |> Config.read!()
      end
    end
  end
end
