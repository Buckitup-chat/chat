defmodule ChatWeb.Recovery.ReadControllerTest do
  @moduledoc """
  Not async: the recovery config is one per VM. Unless a test says otherwise the
  indexer does not run and no RPC can be reached, as on a device that is offline.
  """

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryReadApiFixtures

  alias Chat.Recovery.Indexer
  alias Chat.Recovery.Indexer.Cursor
  alias Chat.Repo
  alias Chat.Test.RecoveryChain
  alias Chat.Test.RecoveryChainRpc

  setup do
    configure_chain()
    index_chain()
  end

  test "answers what the TypeScript read API answers", %{conn: conn} do
    configure_chain(%{rpc_url: start_chain_rpc()})
    responses = recorded()["responses"]
    assert length(responses) == 100

    for %{"path" => path, "status" => status, "body" => body} <- responses do
      response = get(conn, "/recovery/api" <> path)

      assert {path, body} == {path, json_response(response, status)}
    end
  end

  defp start_chain_rpc do
    start_supervised!(
      {Plug.Cowboy,
       scheme: :http, plug: RecoveryChainRpc, options: [port: 0, ref: RecoveryChainRpc]}
    )

    "http://127.0.0.1:#{:ranch.get_port(RecoveryChainRpc)}"
  end

  test "health has the TypeScript fields and where the index stands", %{conn: conn} do
    health = conn |> get("/recovery/api/health") |> json_response(200)

    assert [] == Map.keys(recorded()["health"]) -- Map.keys(health)

    assert %{
             "status" => "degraded",
             "chainId" => 10,
             "db" => %{"ok" => true, "state" => "connected"},
             "indexing" => false
           } = health

    assert recorded()["last_block"] == health["indexed_block"]
    assert recorded()["head_block"] == health["head_block"]
    assert recorded()["head_block"] == health["head"]
  end

  test "health is degraded while the indexer runs but cannot reach the chain", %{conn: conn} do
    ExUnit.CaptureLog.capture_log(fn ->
      start_supervised!({Indexer, []})

      assert %{"status" => "degraded", "indexing" => true} = health(conn)
    end)
  end

  test "health is ok for a minute after the indexer last read the chain", %{conn: conn} do
    Req.Test.set_req_test_to_shared()
    on_exit(&Req.Test.set_req_test_to_private/0)
    RecoveryChain.stub(recorded()["head_block"], recorded()["logs"])

    start_supervised!(
      {Indexer, rpc_opts: RecoveryChain.rpc_opts(), poll_every: :timer.minutes(5)}
    )

    wait_for_pass!()
    assert %{"status" => "ok", "indexing" => true} = health(conn)

    # As the indexer leaves it when every pass since has failed
    :persistent_term.put({Indexer, :last_pass}, System.monotonic_time(:second) - 61)
    assert %{"status" => "degraded", "indexing" => true} = health(conn)
  end

  defp health(conn), do: conn |> get("/recovery/api/health") |> json_response(200)

  defp wait_for_pass!(attempts \\ 100) do
    cond do
      Indexer.status().last_pass_age -> :ok
      attempts == 0 -> raise "the indexer made no pass"
      true -> Process.sleep(10) && wait_for_pass!(attempts - 1)
    end
  end

  test "before anything is indexed it says so, and does not say that there are no secrets", %{
    conn: conn
  } do
    Repo.delete_all(Cursor)

    for path <- [
          "/secrets?owner=#{address()}",
          "/secrets/#{bytes32()}",
          "/secrets/#{bytes32()}/guardians",
          "/secrets/#{bytes32()}/round-state",
          "/secrets/#{bytes32()}/can-decrypt?account=#{address()}",
          "/meta-address?wallet=#{address()}",
          "/events"
        ] do
      assert %{"message" => "Not indexed yet"} =
               conn |> get("/recovery/api" <> path) |> json_response(503)
    end

    assert %{"status" => "degraded", "indexed_block" => nil} = health(conn)
  end

  test "a share cannot be told while the chain is unreachable", %{conn: conn} do
    path = "/recovery/api/secrets/#{bytes32()}/shares/#{address()}"

    assert %{"statusCode" => 503, "error" => "Service Unavailable"} =
             conn |> get(path) |> json_response(503)

    configure_chain(%{rpc_url: nil})

    assert %{"message" => "The chain is unreachable"} =
             conn |> get(path) |> json_response(503)
  end

  test "events come 100 at a time by default, and a limit must be a positive integer", %{
    conn: conn
  } do
    for limit <- ["0", "-1", "abc", "1.5"] do
      assert %{"statusCode" => 400} =
               conn |> get("/recovery/api/events", %{limit: limit}) |> json_response(400)
    end

    assert [_, _] = conn |> get("/recovery/api/events", %{limit: "2"}) |> json_response(200)
  end

  test "parameters nothing can match do not raise", %{conn: conn} do
    for {path, status} <- [
          {"/secrets?owner=%00", 200},
          {"/secrets?owner[]=a", 400},
          {"/secrets/%00", 404},
          {"/events?name=%00", 200},
          {"/events?id[a]=1", 400},
          {"/meta-address?wallet=%00&scheme=%00", 404},
          {"/meta-address?wallet[]=a", 400},
          {"/secrets/#{bytes32()}/can-decrypt?account[]=a", 400}
        ] do
      assert conn |> get("/recovery/api" <> path) |> json_response(status)
    end
  end

  test "a meta-address query is refused for what is wrong with it", %{conn: conn} do
    wallet = "wallet=" <> address()

    for {query, message} <- [
          {wallet <> "&scheme[]=1", "scheme must be a string"},
          {"scheme[]=1", "wallet query param is required"},
          {"wallet[]=a&scheme=0", "wallet query param is required"}
        ] do
      assert %{"message" => ^message} =
               conn |> get("/recovery/api/meta-address?" <> query) |> json_response(400)
    end
  end

  test "without contracts configured it says so", %{conn: conn} do
    configure_chain(%{secret_recovery_address: nil})

    for path <- [
          "/secrets?owner=#{address()}",
          "/secrets/#{bytes32()}",
          "/secrets/#{bytes32()}/can-decrypt?account=#{address()}",
          "/secrets/#{bytes32()}/shares/#{address()}",
          "/events"
        ] do
      assert %{"message" => "No recovery contracts configured"} =
               conn |> get("/recovery/api" <> path) |> json_response(503)
    end

    assert %{"db" => %{"ok" => true}, "indexing" => false} =
             conn |> get("/recovery/api/health") |> json_response(200)
  end

  test "any origin may read", %{conn: conn} do
    response =
      conn
      |> put_req_header("origin", "https://elsewhere.example")
      |> get("/recovery/api/events")

    assert ["*"] == get_resp_header(response, "access-control-allow-origin")
  end

  # Helpers

  defp bytes32, do: "0x" <> String.duplicate("ab", 32)
  defp address, do: "0x" <> String.duplicate("12", 20)
end
