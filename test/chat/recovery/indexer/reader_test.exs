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

  # The reader stays 5 blocks behind the head, so this one lets it reach @last
  @head @last + 5

  test "the first pass reads from the start block and stores every event" do
    RecoveryChain.stub(@head)

    assert {:ok, :caught_up} = pass()
    assert_received {:read, @first..@last//1}

    assert length(RecoveryChain.logs()) == count_events()
    assert %Cursor{indexed_block: @last, head_block: @head} = cursor()
  end

  test "an event is stored decoded, with its block's time" do
    RecoveryChain.stub(@head)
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
    RecoveryChain.stub(@head)
    pass()
    RecoveryChain.stub(@head + 10)

    assert {:ok, :caught_up} = pass()
    assert_received {:read, from.._//1} when from == @last + 1

    assert {:ok, :caught_up} = pass(rewind?: true, reorg_depth: 20)
    assert_received {:read, from..to//1} when from == @last + 10 + 1 - 20 and to == @last + 10

    assert length(RecoveryChain.logs()) == count_events()
  end

  test "a rewind stops at the start block" do
    RecoveryChain.stub(@head)
    pass()
    assert_received {:read, _}

    assert {:ok, :caught_up} = pass(rewind?: true, reorg_depth: 10_000)
    assert_received {:read, @first.._//1}
  end

  test "a long way behind is read range by range" do
    start = @first - 3_000
    RecoveryChain.stub(@head)

    assert {:ok, :behind} = pass(start_block: start)
    assert 0 == count_events()
    assert {:ok, :caught_up} = pass(start_block: start)
    assert length(RecoveryChain.logs()) == count_events()
  end

  test "a pass reads no more blocks than it is given" do
    RecoveryChain.stub(@head)

    assert {:ok, :behind} = pass(range: 10)
    assert_received {:read, @first..to//1} when to == @first + 9
  end

  test "a re-read range replaces what a reorg moved" do
    [moved | rest] = logs = RecoveryChain.logs()
    RecoveryChain.stub(@head)
    pass()

    RecoveryChain.stub(@head, [%{moved | "logIndex" => "0x7fff"} | rest])
    assert {:ok, :caught_up} = pass(rewind?: true, reorg_depth: 10_000)

    assert length(logs) == count_events()
    assert %IndexedEvent{} = Repo.get_by(IndexedEvent, log_index: 0x7FFF)
  end

  test "the block's time in the log is taken over asking for the block" do
    logs = Enum.map(RecoveryChain.logs(), &Map.put(&1, "blockTimestamp", "0x10"))
    RecoveryChain.stub(@head, logs)

    assert {:ok, :caught_up} = pass()
    assert Repo.exists?(IndexedEvent)
    refute IndexedEvent |> where([e], e.block_timestamp != 16) |> Repo.exists?()
  end

  test "an RPC node on another chain is told apart" do
    RecoveryChain.stub(@head)
    assert :ok = Reader.check_chain(source())

    assert {:error, "RPC_URL is on chain 10, CHAIN_ID is 1"} =
             Reader.check_chain(source_expecting_chain(1))
  end

  defp source_expecting_chain(chain_id) do
    %{source() | deployment: %{RecoveryChain.deployment() | chain_id: chain_id}}
  end

  test "with every block up to the head indexed there is none to read" do
    RecoveryChain.stub(@head)
    pass()

    assert {:ok, :idle} = pass()
  end

  test "an RPC node whose head is before what is indexed is not at the chain's head" do
    RecoveryChain.stub(@head)
    pass()
    RecoveryChain.stub(@head - 1)

    assert {:ok, :waiting} = pass()
  end

  test "a rewind does not start on an RPC node whose head is before what is indexed" do
    RecoveryChain.stub(@head)
    pass()
    assert_received {:read, _}
    RecoveryChain.stub(@head - 3)

    assert {:ok, :waiting} = pass(rewind?: true, reorg_depth: 20)
    refute_received {:read, _}
    assert %Cursor{indexed_block: @last, head_block: head} = cursor()
    assert head == @head - 3
  end

  test "a rewind with the head exactly at what is indexed reads the range again" do
    RecoveryChain.stub(@head)
    pass()
    assert_received {:read, _}

    assert {:ok, :caught_up} = pass(rewind?: true, reorg_depth: 20)
    assert_received {:read, from..@last//1} when from == @last + 1 - 20
  end

  test "before the start block it notes the head only" do
    RecoveryChain.stub(@first)

    assert {:ok, :waiting} = pass()
    refute_received {:read, _}
    assert %Cursor{indexed_block: nil, head_block: @first} = cursor()
  end

  test "another start block is another cursor" do
    RecoveryChain.stub(@head)
    pass()

    other = RecoveryChain.deployment(@first - 1)
    assert nil == Store.cursor(Repo, other)
  end

  test "a log that does not decode is skipped, the rest are stored" do
    [broken | rest] = RecoveryChain.logs()
    RecoveryChain.stub(@head, [%{broken | "data" => "0x00"} | rest])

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
