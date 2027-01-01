defmodule Chat.Test.RecoveryChain do
  @moduledoc """
  A chain to index in tests: answers the JSON-RPC reads of the indexer out of
  the real OP Mainnet logs in `apps/recovery_core/test/fixtures/op_mainnet_logs.json`.

  Stubs `Req.Test` under its own name; pass `rpc_opts/0` to what reads it.
  Every `eth_getLogs` range is sent to the process that made the chain.
  """

  @fixture "apps/recovery_core/test/fixtures/op_mainnet_logs.json"

  @first_block 157_814_054
  @last_block 157_814_087

  @doc "First and last block of the fixture that hold an event"
  def first_block, do: @first_block
  def last_block, do: @last_block

  def rpc_opts, do: [plug: {Req.Test, __MODULE__}]

  def deployment(start_block \\ @first_block) do
    %{
      chain_id: 10,
      secret_recovery_address: "0x45907bd5636ccece1819fcd6433dec71c78f3bb3",
      key_registry_address: "0x8364c4550ca2171a9bb2277b74c8b73ae2ebf21c",
      start_block: start_block
    }
  end

  def logs, do: @fixture |> File.read!() |> Jason.decode!() |> Enum.map(& &1["raw"])

  @doc """
  The chain as it is with `head` the latest block, holding `logs`. The RPC fails
  to give logs of a range that reaches `opts[:refuse_from]`.
  """
  def stub(head, logs \\ logs(), opts \\ []) do
    owner = self()
    # Any integer sorts before an atom: by default nothing is refused
    refuse_from = Keyword.get(opts, :refuse_from, :never)

    stub_answers(fn
      %{"method" => "eth_blockNumber"} ->
        %{"result" => quantity(head)}

      %{"method" => "eth_chainId"} ->
        %{"result" => quantity(deployment().chain_id)}

      %{"method" => "eth_getBlockByNumber", "params" => [number, false]} ->
        %{"result" => %{"timestamp" => number |> block_timestamp() |> quantity()}}

      %{"method" => "eth_getLogs", "params" => [filter]} ->
        range = number(filter["fromBlock"])..number(filter["toBlock"])//1
        send(owner, {:read, range})

        if range.last >= refuse_from,
          do: %{"error" => %{"code" => -32_000, "message" => "busy"}},
          else: %{"result" => Enum.filter(logs, &(number(&1["blockNumber"]) in range))}
    end)
  end

  @doc "`answer` maps a decoded JSON-RPC request to the `result` or `error` of its response"
  def stub_answers(answer) do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      Req.Test.json(conn, body |> Jason.decode!() |> answer.())
    end)
  end

  @doc "A made-up but distinct time per block"
  def block_timestamp("0x" <> _ = block), do: block |> number() |> block_timestamp()
  def block_timestamp(block), do: 1_700_000_000 + block * 2

  defp number("0x" <> hex), do: String.to_integer(hex, 16)
  defp quantity(number), do: "0x" <> Integer.to_string(number, 16)
end
