defmodule Chat.Recovery.ConfigTest do
  use ExUnit.Case, async: false

  alias Chat.Recovery.Config

  @services [:indexer, :notifications, :node, :gateway]

  @chain %{
    "RPC_URL" => "https://rpc.example",
    "SECRET_RECOVERY_ADDRESS" => "0x45907bD5636CCECE1819fCd6433DEC71C78F3BB3",
    "KEY_REGISTRY_ADDRESS" => "0x8364c4550CA2171A9bB2277B74C8B73ae2eBF21c",
    "CHAIN_ID" => "10"
  }

  @variables Map.keys(@chain) ++
               ~W(START_BLOCK REORG_DEPTH RECOVERY_GATEWAY) ++
               ~W(INDEXER_ENABLED NOTIFICATIONS_ENABLED NODE_ALLOWED) ++
               ~W(RECOVERY_NODE_MODE RECOVERY_NODE_URL RECOVERY_NODE_PORT) ++
               ~W(RECOVERY_NODE_DIR RECOVERY_NODE_OWNER)

  @owner "u_" <> String.duplicate("ab", 64)

  setup :restore_config

  describe "with no env vars" do
    setup do: setup_config(%{})

    test "returns the spec defaults" do
      assert Config.reorg_depth() == 64
      assert Config.gateway() == :off

      assert Config.chain_id() == nil
      assert Config.rpc_url() == nil
      assert Config.secret_recovery_address() == nil
      assert Config.key_registry_address() == nil
      assert Config.start_block() == nil
    end

    test "every service is disabled" do
      assert enabled_services() == []
    end
  end

  describe "with the chain configured" do
    test "enables the services, the gateway only when asked for" do
      setup_config(@chain)
      assert enabled_services() == [:indexer, :notifications, :node]

      @chain |> Map.put("RECOVERY_GATEWAY", "vouched") |> setup_config()
      assert Config.gateway() == :vouched
      assert enabled_services() == @services
    end

    test "reads the deployment variables" do
      @chain
      |> Map.merge(%{"START_BLOCK" => "157813997", "REORG_DEPTH" => "12"})
      |> setup_config()

      assert Config.chain_id() == 10
      assert Config.start_block() == 157_813_997
      assert Config.reorg_depth() == 12
      assert Config.rpc_url() == @chain["RPC_URL"]
      assert Config.secret_recovery_address() == @chain["SECRET_RECOVERY_ADDRESS"]
      assert Config.key_registry_address() == @chain["KEY_REGISTRY_ADDRESS"]
    end

    test "a switch turns off its own service only" do
      for {variable, service} <- [
            {"INDEXER_ENABLED", :indexer},
            {"NOTIFICATIONS_ENABLED", :notifications},
            {"NODE_ALLOWED", :node}
          ] do
        @chain |> Map.put(variable, "false") |> setup_config()

        assert enabled_services() == [:indexer, :notifications, :node] -- [service]
      end
    end
  end

  test "a missing RPC URL or contract address disables everything" do
    for variable <- Map.keys(@chain) -- ["CHAIN_ID"] do
      @chain
      |> Map.merge(%{variable => "", "RECOVERY_GATEWAY" => "open"})
      |> setup_config()

      assert enabled_services() == []
    end
  end

  test "a malformed variable fails with its name" do
    for {variable, value} <- [
          {"CHAIN_ID", "op"},
          {"START_BLOCK", "0"},
          {"REORG_DEPTH", "6_4"},
          {"RECOVERY_GATEWAY", "public"},
          {"NODE_ALLOWED", "yes"},
          {"RPC_URL", "rpc.example"},
          {"RPC_URL", "ftp://rpc.example"},
          {"RPC_URL", "https://"},
          {"SECRET_RECOVERY_ADDRESS", "0x45907bD5"},
          {"KEY_REGISTRY_ADDRESS", "8364c4550CA2171A9bB2277B74C8B73ae2eBF21c"}
        ] do
      assert_raise ArgumentError, ~r/^#{variable} must be/, fn ->
        setup_config(%{variable => value})
      end
    end
  end

  test "websocket RPC URLs are accepted" do
    for url <- ["ws://rpc.example:8546", "wss://rpc.example"] do
      @chain |> Map.put("RPC_URL", url) |> setup_config()

      assert Config.rpc_url() == url
    end
  end

  test "the chain without CHAIN_ID fails the boot" do
    assert_raise ArgumentError, ~r/^CHAIN_ID must be set/, fn ->
      @chain |> Map.delete("CHAIN_ID") |> setup_config()
    end
  end

  describe "the node mode" do
    test "runs the node in the chat VM by default" do
      setup_config(%{})

      assert Config.node_mode() == :vm
      assert Config.node_url() == "http://127.0.0.1:4401"
      assert Config.node_port() == 4401
      assert Config.node_dir() == nil
    end

    test "reads the proxy's and the node process's variables" do
      setup_config(%{
        "RECOVERY_NODE_MODE" => "proxy",
        "RECOVERY_NODE_URL" => "http://127.0.0.1:5001"
      })

      assert {Config.node_mode(), Config.node_url()} == {:proxy, "http://127.0.0.1:5001"}

      setup_config(%{
        "RECOVERY_NODE_MODE" => "process",
        "RECOVERY_NODE_PORT" => "5001",
        "RECOVERY_NODE_DIR" => "/var/lib/recovery-node",
        "RECOVERY_NODE_OWNER" => @owner
      })

      assert {Config.node_mode(), Config.node_port(), Config.node_dir(), Config.node_owner()} ==
               {:process, 5001, "/var/lib/recovery-node", @owner}
    end

    test "a malformed variable fails with its name" do
      for {variable, value} <- [
            {"RECOVERY_NODE_MODE", "cluster"},
            {"RECOVERY_NODE_URL", "https://127.0.0.1:4401"},
            {"RECOVERY_NODE_PORT", "0"},
            {"RECOVERY_NODE_OWNER", "u_12"}
          ] do
        assert_raise ArgumentError, ~r/^#{variable} must be/, fn ->
          setup_config(%{variable => value})
        end
      end
    end

    test "the node process without its directory or owner fails the boot" do
      required = %{"RECOVERY_NODE_DIR" => "/var/lib/node", "RECOVERY_NODE_OWNER" => @owner}

      for {missing, _value} <- required do
        env = required |> Map.delete(missing) |> Map.put("RECOVERY_NODE_MODE", "process")

        assert_raise ArgumentError, ~r/^#{missing} must be set/, fn -> setup_config(env) end
      end
    end
  end

  # Helpers

  defp enabled_services, do: Enum.filter(@services, &Config.enabled?/1)

  defp setup_config(env) do
    Enum.each(@variables, &System.delete_env/1)
    System.put_env(env)
    Config.setup()
  end

  defp restore_config(_context) do
    env = Map.new(@variables, &{&1, System.get_env(&1)})
    config = :persistent_term.get(Config)

    on_exit(fn ->
      System.put_env(env)
      :persistent_term.put(Config, config)
    end)
  end
end
