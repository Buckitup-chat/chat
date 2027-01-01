defmodule RecoveryCore.Eth.RpcTest do
  use ExUnit.Case, async: true

  alias RecoveryCore.Eth.Rpc

  @url "http://rpc.test"

  test "eth_blockNumber answers the number" do
    stub(fn %{"method" => "eth_blockNumber"} -> %{"result" => "0x9929645"} end)

    assert {:ok, 160_601_669} = Rpc.block_number(@url, opts())
  end

  test "eth_chainId answers the chain" do
    stub(fn %{"method" => "eth_chainId"} -> %{"result" => "0xa"} end)

    assert {:ok, 10} = Rpc.chain_id(@url, opts())
  end

  test "eth_getBlockByNumber answers the block's timestamp" do
    stub(fn %{"method" => "eth_getBlockByNumber", "params" => ["0x10", false]} ->
      %{"result" => %{"timestamp" => "0x6553f100"}}
    end)

    assert {:ok, 1_700_000_000} = Rpc.block_timestamp(@url, 16, opts())
  end

  test "eth_getBlockByNumber takes a block tag" do
    stub(fn %{"method" => "eth_getBlockByNumber", "params" => ["latest", false]} ->
      %{"result" => %{"timestamp" => "0x6553f100"}}
    end)

    assert {:ok, 1_700_000_000} = Rpc.block_timestamp(@url, "latest", opts())
  end

  test "an unknown block is :unreachable" do
    stub(fn _ -> %{"result" => nil} end)

    assert {:error, :unreachable} = Rpc.block_timestamp(@url, 16, opts())
  end

  test "eth_getLogs answering no list is :unreachable" do
    stub(fn %{"method" => "eth_getLogs"} -> %{"result" => nil} end)

    assert {:error, :unreachable} = Rpc.get_logs(@url, 1..2, ["0xabc"], [], opts())
  end

  test "eth_getLogs sends the range, addresses and topics" do
    stub(fn %{"method" => "eth_getLogs", "params" => [filter]} ->
      assert %{
               "fromBlock" => "0x10",
               "toBlock" => "0x20",
               "address" => ["0xabc"],
               "topics" => ["0x01"]
             } =
               filter

      %{"result" => [%{"logIndex" => "0x0"}]}
    end)

    assert {:ok, [%{"logIndex" => "0x0"}]} =
             Rpc.get_logs(@url, 16..32, ["0xabc"], ["0x01"], opts())
  end

  test "eth_call sends the calldata at the block" do
    stub(fn %{"method" => "eth_call", "params" => [%{"to" => "0xc0", "data" => "0xd0"}, "0x5"]} ->
      %{"result" => "0x01"}
    end)

    assert {:ok, "0x01"} = Rpc.call(@url, "0xc0", "0xd0", 5, opts())
  end

  test "eth_call answering no hex string is :unreachable" do
    for result <- [nil, 5, "01", %{}] do
      stub(fn _ -> %{"result" => result} end)

      assert {:error, :unreachable} = Rpc.call(@url, "0xc0", "0xd0", "latest", opts())
    end
  end

  test "a JSON-RPC error is {:rpc, code, message, data}" do
    for data <- ["0x9a117e98", "Reverted 0x9a117e98", %{"see" => "docs"}] do
      stub(fn _ ->
        %{"error" => %{"code" => 3, "message" => "execution reverted", "data" => data}}
      end)

      assert {:error, {:rpc, 3, "execution reverted", data}} ==
               Rpc.call(@url, "0xc0", "0xd0", "latest", opts())
    end
  end

  test "a JSON-RPC error on a non-200 status is still the node's answer" do
    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{"error" => %{"code" => 3, "message" => "execution reverted"}})
    end)

    assert {:error, {:rpc, 3, "execution reverted", nil}} =
             Rpc.call(@url, "0xc0", "0xd0", "latest", opts())
  end

  test "an error object without a code or a text message is :unreachable" do
    for error <- [%{"code" => 3, "message" => nil}, %{"code" => "3", "message" => "busy"}, "busy"] do
      stub(fn _ -> %{"error" => error} end)

      assert {:error, :unreachable} = Rpc.block_number(@url, opts())
    end
  end

  test "a block number that is not a quantity is :unreachable" do
    for result <- [nil, 5, "12", "0x", "0xzz", "0x-1"] do
      stub(fn _ -> %{"result" => result} end)

      assert {:error, :unreachable} = Rpc.block_number(@url, opts())
    end
  end

  test "a timeout is :unreachable" do
    Req.Test.stub(__MODULE__, &Req.Test.transport_error(&1, :timeout))

    assert {:error, :unreachable} = Rpc.block_number(@url, opts())
  end

  test "an answer without a JSON-RPC body is :unreachable" do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 429, "slow down"))
    assert {:error, :unreachable} = Rpc.block_number(@url, opts())

    Req.Test.stub(__MODULE__, &Req.Test.html(&1, "<h1>bad gateway</h1>"))
    assert {:error, :unreachable} = Rpc.block_number(@url, opts())
  end

  defp stub(answer) do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)

      Req.Test.json(
        conn,
        Map.merge(%{"jsonrpc" => "2.0", "id" => request["id"]}, answer.(request))
      )
    end)
  end

  defp opts, do: [plug: {Req.Test, __MODULE__}]
end
