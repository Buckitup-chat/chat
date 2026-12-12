defmodule Chat.Recovery.Indexer.ReaderTest do
  use ChatWeb.DataCase, async: true

  import ExUnit.CaptureLog

  alias Chat.Recovery.Indexer.Cursor
  alias Chat.Recovery.Indexer.IndexedEvent
  alias Chat.Recovery.Indexer.Reader
  alias Chat.Recovery.Indexer.Store
  alias Chat.Test.RecoveryChain

  @first RecoveryChain.first_block()
  @last RecoveryChain.last_block()

  # The reader stays this many blocks behind the head
  @behind 5

  test "the first pass reads from the start block and stores every event" do
    RecoveryChain.stub(@last + @behind)

    assert {:ok, :caught_up} = pass()
    assert_received {:read, @first..@last//1}

    assert length(RecoveryChain.logs()) == count_events()
    assert %Cursor{indexed_block: @last, head_block: head} = cursor()
    assert @last + @behind == head
  end

  test "an event is stored decoded, with its block's time" do
    RecoveryChain.stub(@last + @behind)
    pass()

    assert %IndexedEvent{
             address: "0x45907bd5636ccece1819fcd6433dec71c78f3bb3",
             block_number: 157_814_056,
             log_index: 267,
             block_timestamp: timestamp,
             args: %{
               "version" => 1,
               "stealth_address" => "0x1abf116f9d037f43478b4006e852014f9ca32390"
             }
           } = Repo.get_by!(IndexedEvent, name: "GuardianShareSet")

    assert RecoveryChain.block_timestamp(157_814_056) == timestamp
  end

  test "goes on after the cursor, and rewinds by the reorg depth without duplicates" do
    RecoveryChain.stub(@last + @behind)
    pass()
    RecoveryChain.stub(@last + @behind + 10)

    assert {:ok, :caught_up} = pass()
    assert_received {:read, from.._//1} when from == @last + 1

    assert {:ok, :caught_up} = pass(rewind?: true, reorg_depth: 20)
    assert_received {:read, from..to//1} when from == @last + 10 + 1 - 20 and to == @last + 10

    assert length(RecoveryChain.logs()) == count_events()
  end

  test "a rewind stops at the start block" do
    RecoveryChain.stub(@last + @behind)
    pass()
    assert_received {:read, _}

    assert {:ok, :caught_up} = pass(rewind?: true, reorg_depth: 10_000)
    assert_received {:read, @first.._//1}
  end

  test "a long way behind is read range by range" do
    start = @first - 3_000
    RecoveryChain.stub(@last + @behind)

    assert {:ok, :behind} = pass(start_block: start)
    assert 0 == count_events()
    assert {:ok, :caught_up} = pass(start_block: start)
    assert length(RecoveryChain.logs()) == count_events()
  end

  test "a pass reads no more blocks than it is given" do
    RecoveryChain.stub(@last + @behind)

    assert {:ok, :behind} = pass(range: 10)
    assert_received {:read, @first..to//1} when to == @first + 9
  end

  test "a re-read range replaces what a reorg moved" do
    [moved | rest] = logs = RecoveryChain.logs()
    RecoveryChain.stub(@last + @behind)
    pass()

    RecoveryChain.stub(@last + @behind, [%{moved | "logIndex" => "0x7fff"} | rest])
    assert {:ok, :caught_up} = pass(rewind?: true, reorg_depth: 10_000)

    assert length(logs) == count_events()
    assert %IndexedEvent{} = Repo.get_by(IndexedEvent, log_index: 0x7FFF)
  end

  test "the block's time in the log is taken over asking for the block" do
    logs = Enum.map(RecoveryChain.logs(), &Map.put(&1, "blockTimestamp", "0x10"))
    RecoveryChain.stub(@last + @behind, logs)

    assert {:ok, :caught_up} = pass()
    assert Repo.exists?(IndexedEvent)
    refute IndexedEvent |> where([e], e.block_timestamp != 16) |> Repo.exists?()
  end

  test "an RPC node on another chain is told apart" do
    RecoveryChain.stub(@last + @behind)
    assert :ok = Reader.check_chain(source())

    assert {:error, "RPC_URL is on chain 10, CHAIN_ID is 1"} =
             Reader.check_chain(source_expecting_chain(1))
  end

  defp source_expecting_chain(chain_id) do
    %{source() | deployment: %{RecoveryChain.deployment() | chain_id: chain_id}}
  end

  test "with no block to read it notes the head only" do
    RecoveryChain.stub(@first)

    assert {:ok, :idle} = pass()
    refute_received {:read, _}
    assert %Cursor{indexed_block: nil, head_block: @first} = cursor()
  end

  test "another start block is another cursor" do
    RecoveryChain.stub(@last + @behind)
    pass()

    other = RecoveryChain.deployment(@first - 1)
    assert nil == Store.cursor(Repo, other)
  end

  test "a log that does not decode is skipped, the rest are stored" do
    [broken | rest] = RecoveryChain.logs()
    RecoveryChain.stub(@last + @behind, [%{broken | "data" => "0x00"} | rest])

    log = capture_log(fn -> assert {:ok, :caught_up} = pass() end)

    assert log =~ broken["transactionHash"]
    assert length(rest) == count_events()
  end

  test "an RPC failure or an answer that is not logs stores nothing" do
    for logs_answer <- [
          %{"error" => %{"code" => -32_005, "message" => "too many results"}},
          %{"result" => nil},
          %{"result" => [%{"topics" => []}]},
          %{"result" => [RecoveryChain.logs() |> hd() |> Map.put("blockNumber", nil)]}
        ] do
      RecoveryChain.stub_answers(fn
        %{"method" => "eth_blockNumber"} -> %{"result" => "0xffffffff"}
        %{"method" => "eth_getLogs"} -> logs_answer
      end)

      assert {:error, _} = pass()
    end

    assert nil == cursor()
  end

  # Helpers

  defp pass(opts \\ []) do
    Reader.pass(
      Repo,
      source(opts),
      Keyword.get(opts, :rewind?, false),
      Keyword.get(opts, :range, Reader.max_range())
    )
  end

  defp source(opts \\ []) do
    %{
      deployment: opts |> Keyword.get(:start_block, @first) |> RecoveryChain.deployment(),
      rpc_url: "http://rpc.test",
      rpc_opts: RecoveryChain.rpc_opts(),
      reorg_depth: Keyword.get(opts, :reorg_depth, 64)
    }
  end

  defp cursor, do: Store.cursor(Repo, RecoveryChain.deployment())
  defp count_events, do: Repo.aggregate(IndexedEvent, :count)
end
