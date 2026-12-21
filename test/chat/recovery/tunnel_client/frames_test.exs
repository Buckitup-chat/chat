defmodule Chat.Recovery.TunnelClient.FramesTest do
  use ExUnit.Case, async: true

  import Chat.Test.RecoveryGatewayFixtures, only: [node_key: 0, node_signer: 1, tunnel_proof: 3]

  alias Chat.Recovery.TunnelClient.Frames

  test "each public route is served by its op, path and query over the body" do
    for {method, path, query, op, args} <- [
          {"GET", "/health", "", :health, %{}},
          {"GET", "/info", "", :info, %{}},
          {"POST", "/shares", "", :deposit, %{"share" => "x"}},
          {"GET", "/shares/s1", "nonce=n&id=other", :holding,
           %{"id" => "s1", "nonce" => "n", "share" => "x"}},
          {"POST", "/shares/s1/release", "", :release, %{"id" => "s1", "share" => "x"}}
        ] do
      frame = %{
        "req_id" => "r",
        "method" => method,
        "path" => path,
        "query" => query,
        "body" => %{"share" => "x"}
      }

      assert %{req_id: "r", status: 200, body: %{op: ^op, args: ^args}} =
               Frames.answer(frame, fn op, args -> {:ok, %{op: op, args: args}} end)
    end
  end

  test "any other route answers 404 without reaching the node" do
    for {method, path} <- [
          {"GET", "/endorsement/draft"},
          {"POST", "/endorsement"},
          {"GET", "/shares"},
          {"DELETE", "/shares/s1"},
          {"GET", "/shares/s1/release/more"}
        ] do
      frame = %{"req_id" => "r", "method" => method, "path" => path, "query" => "", "body" => %{}}

      assert %{status: 404, body: %{error: "not_found"}} =
               Frames.answer(frame, fn _op, _args -> flunk("reached the node") end)
    end

    assert %{status: 404} =
             Frames.answer(%{"req_id" => "r"}, fn _, _ -> flunk("reached the node") end)
  end

  test "statuses are the node routes' own" do
    frame = %{
      "req_id" => "r",
      "method" => "GET",
      "path" => "/health",
      "query" => "",
      "body" => %{}
    }

    assert %{status: 503, body: %{error: "not_running", reason: :offline}} =
             Frames.answer(frame, fn _, _ -> {:error, :not_running, :offline} end)

    assert %{status: 401, body: %{error: :nonce_used}} =
             Frames.answer(frame, fn _, _ -> {:error, :refused, :nonce_used} end)
  end

  test "a request that fails is answered still, with its req_id" do
    frame = %{
      "req_id" => "r",
      "method" => "GET",
      "path" => "/shares/s1",
      "query" => "",
      "body" => %{}
    }

    for call <- [
          fn _, _ -> {:error, :refused, :reason_no_status_knows} end,
          fn _, _ -> raise "boom" end,
          fn _, _ -> exit({:timeout, :call}) end,
          fn _, _ -> throw(:up) end
        ] do
      assert %{req_id: "r", status: 500, body: %{error: "internal"}} == Frames.answer(frame, call)
    end

    assert %{req_id: "r", status: 400, body: %{error: "malformed"}} ==
             Frames.answer(%{frame | "query" => "nonce=%ff"}, fn _, _ -> {:ok, %{}} end)
  end

  test "the registration carries the node key's proof over the gateway's host and challenge" do
    key = node_key()
    challenge = :crypto.strong_rand_bytes(32)

    assert Frames.registration(%{"id" => key.id}, challenge, "gw.example", node_signer(key)) ==
             %{descriptor: %{"id" => key.id}, sig: tunnel_proof(key, challenge, "gw.example")}
  end
end
