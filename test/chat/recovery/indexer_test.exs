defmodule Chat.Recovery.IndexerTest do
  # One named process, the global config and the shared Req stub
  use ChatWeb.DataCase, async: false

  import ExUnit.CaptureLog

  alias Chat.Recovery.Config
  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Indexer
  alias Chat.Recovery.Indexer.IndexedEvent
  alias Chat.Test.RecoveryChain

  @first RecoveryChain.first_block()
  @last RecoveryChain.last_block()
  @behind 5
  @reorg_depth 3
  @head @last + @behind

  setup {Req.Test, :set_req_test_to_shared}
  setup :configure

  test "indexes from the start block and reports where it is" do
    RecoveryChain.stub(@head)
    start_indexer()

    # The first test of a run can wait for the app to warm up
    assert_receive {:read, @first..@last//1}, 1_000
    wait_until_indexed!(@last)

    assert %{indexing: true, indexed_block: @last, head_block: @head} = Indexer.status()

    assert length(RecoveryChain.logs()) == Repo.aggregate(IndexedEvent, :count)
  end

  test "back after an offline period it re-reads the reorg depth and misses nothing" do
    midway = 157_814_060
    RecoveryChain.stub(midway + @behind)
    start_indexer()
    wait_until_indexed!(midway)
    stop_supervised!(Indexer)

    assert %{indexing: false, indexed_block: ^midway} = Indexer.status()

    RecoveryChain.stub(@head)
    start_indexer()
    wait_until_indexed!(@last)

    assert_received {:read, from..@last//1} when from == midway + 1 - @reorg_depth
    assert length(RecoveryChain.logs()) == Repo.aggregate(IndexedEvent, :count)
  end

  test "an RPC error backs off, and the process goes on once the RPC answers" do
    stub_busy_rpc()

    log =
      capture_log(fn ->
        pid = start_indexer(poll_every: 20)
        [t1, t2, t3, t4] = for _ <- 1..4, do: next_ask!()

        # 20, 40 and 80 ms, give or take the scheduler
        assert t2 - t1 >= 20
        assert t3 - t2 >= 40
        assert t4 - t3 >= 80

        RecoveryChain.stub(@head)
        wait_until_indexed!(@last)
        assert pid == Process.whereis(Indexer)
      end)

    assert log =~ "busy"
  end

  defp stub_busy_rpc do
    test = self()

    RecoveryChain.stub_answers(fn _ ->
      send(test, {:asked, System.monotonic_time(:millisecond)})
      %{"error" => %{"code" => -32_000, "message" => "busy"}}
    end)
  end

  defp next_ask! do
    receive do
      {:asked, at} -> at
    after
      1_000 -> raise "the RPC was not asked"
    end
  end

  test "the last pass is told by its age, and a new process has none" do
    RecoveryChain.stub(@head)
    start_indexer()
    wait_until_indexed!(@last)
    assert Indexer.status().last_pass_age in 0..1
    stop_supervised!(Indexer)

    stub_busy_rpc()

    capture_log(fn ->
      start_indexer(poll_every: 1_000)
      next_ask!()
      assert %{indexing: true, last_pass_age: nil} = Indexer.status()
    end)
  end

  test "a range the RPC refuses is cut until it passes" do
    put_config(%{start_block: @first - 3_000})
    stub_rpc_refusing_ranges_of(500)

    capture_log(fn ->
      start_indexer()
      wait_until_indexed!(@last)
    end)

    # 2000 and 1000 blocks are refused, then it goes on by 500
    assert_received :refused
    assert_received :refused
    refute_received :refused
  end

  defp stub_rpc_refusing_ranges_of(max_blocks) do
    test = self()

    RecoveryChain.stub_answers(fn
      %{"method" => "eth_getLogs", "params" => [%{"fromBlock" => from, "toBlock" => to}]} ->
        if number(to) - number(from) >= max_blocks do
          send(test, :refused)
          %{"error" => %{"code" => -32_005, "message" => "range too wide"}}
        else
          %{"result" => []}
        end

      %{"method" => "eth_chainId"} ->
        %{"result" => "0xa"}

      %{"method" => "eth_blockNumber"} ->
        %{"result" => "0x" <> Integer.to_string(@head, 16)}
    end)
  end

  defp number("0x" <> hex), do: String.to_integer(hex, 16)

  test "an RPC node on another chain does not move the cursor" do
    RecoveryChain.stub(@head)
    put_config(%{chain_id: 1})

    log =
      capture_log(fn ->
        start_indexer()
        Process.sleep(50)
      end)

    assert log =~ "RPC_URL is on chain 10, CHAIN_ID is 1"
    refute_received {:read, _}
  end

  test "a raise in a pass, as of a database that is down, does not stop it" do
    RecoveryChain.stub_answers(fn _ -> raise "boom" end)

    capture_log(fn ->
      pid = start_indexer(poll_every: 10)
      Process.sleep(50)

      RecoveryChain.stub(@head)
      wait_until_indexed!(@last)
      assert pid == Process.whereis(Indexer)
    end)
  end

  describe "as a connectivity service" do
    setup do
      on_exit(fn -> :ets.delete(Connectivity.Registrations, :indexer) end)
    end

    test "the switch does not run it without CHAIN_ID or START_BLOCK, and the log says why" do
      for missing <- [:chain_id, :start_block] do
        put_config(%{missing => nil})

        assert capture_log(&register_indexer/0) =~ "CHAIN_ID and START_BLOCK"

        assert %{indexing: false, indexed_block: nil, head_block: nil} = Indexer.status()
      end
    end

    test "the switch runs it when configured" do
      # Nothing listens there: the pass fails, the process stays
      put_config(%{rpc_url: "http://127.0.0.1:1"})

      capture_log(fn ->
        register_indexer()
        assert %{indexing: true} = Indexer.status()

        put_config(%{indexer: false})
        reconcile!()
        assert %{indexing: false} = Indexer.status()
      end)
    end

    defp register_indexer do
      {id, spec, condition} = Indexer.service()
      Connectivity.register(id, spec, condition)
      reconcile!()
    end
  end

  # Helpers

  defp configure(_context) do
    config = :persistent_term.get(Config)

    # Reconciled, or what the app's own switch started here outlives the test
    on_exit(fn ->
      :persistent_term.put(Config, config)
      reconcile!()
    end)

    RecoveryChain.deployment()
    |> Map.merge(%{rpc_url: "http://rpc.test", reorg_depth: @reorg_depth, indexer: true})
    |> put_config()
  end

  defp put_config(changes),
    do: :persistent_term.put(Config, Config |> :persistent_term.get() |> Map.merge(changes))

  # `reconcile/1` is a cast: a call after it returns once it is done
  defp reconcile! do
    Connectivity.reconcile()
    Connectivity.online?()
  end

  defp start_indexer(opts \\ []) do
    [rpc_opts: RecoveryChain.rpc_opts(), poll_every: 10]
    |> Keyword.merge(opts)
    |> then(&start_supervised!({Indexer, &1}))
  end

  defp wait_until_indexed!(block, attempts \\ 100) do
    cond do
      Indexer.status().indexed_block == block -> :ok
      attempts == 0 -> raise("not indexed up to #{block}: #{inspect(Indexer.status())}")
      true -> Process.sleep(10) && wait_until_indexed!(block, attempts - 1)
    end
  end
end
