defmodule ChatWeb.Recovery.NodeProxyTest do
  @moduledoc """
  Chat as `proxy`: `/recovery/node/*` reaches the node over HTTP on localhost
  (`Custodian.Remote` → `Custodian.Listener`). The node here runs in the test
  VM behind a real listener. Not async: the node and the config are one per VM.
  """

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryWitnessFixtures
  import Custodian.Test.DepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Custodian.Test.ReleaseFixtures
  import ExUnit.CaptureLog

  alias Chat.Pq.KeyWitnessBot
  alias Custodian.Listener

  setup [:allow_node, :stub_node_chain]

  setup do
    owner = create_owner()
    vouch_for_witness(owner)

    # The listener's processes read the chain stub too
    Req.Test.set_req_test_to_shared()
    on_exit(&Req.Test.set_req_test_to_private/0)

    start_supervised!(Custodian.Supervisor)
    await_node()
    start_supervised!({Listener, port: 0})
    configure_node(%{node_mode: :proxy, node_url: "http://127.0.0.1:#{Listener.port()}"})

    %{owner: owner}
  end

  test "deposit, holding check and release work through the proxy", %{conn: conn} do
    owner = wallet()
    id = secret_id()
    stub_secret(owner: owner)

    assert %{"ok" => true, "staged" => false} =
             conn
             |> post("/recovery/node/shares", deposit_request(owner, id))
             |> json_response(200)

    assert %{"version" => 1} == conn |> get("/recovery/node/shares/#{id}") |> json_response(200)

    stub_contract(can_decrypt: true)

    assert %{"share_ecies" => share_ecies} =
             conn
             |> post("/recovery/node/shares/#{id}/release", release_request(owner, id))
             |> json_response(200)

    assert {:ok, "the-share"} = open_release(share_ecies, owner)
  end

  test "the node's refusals come through with their status", %{conn: conn} do
    assert %{"error" => "not_held"} ==
             conn |> get("/recovery/node/shares/#{secret_id()}") |> json_response(404)

    assert %{"error" => "malformed"} ==
             conn |> get("/recovery/node/shares/0x01") |> json_response(400)
  end

  test "the owner's endorsement goes through, a posted key is replaced with that of chat's owner",
       %{conn: conn, owner: owner} do
    draft = conn |> get("/recovery/node/endorsement/draft") |> json_response(200)
    assert %{"url_candidates" => [], "current" => nil} = draft

    stranger = create_account("Stranger")
    posted = draft |> atomized() |> then(&endorsement(stranger, &1))

    stranger_key = Base.encode64(stranger.sign_pkey)

    assert %{"error" => "not_owner"} ==
             conn
             |> post(
               "/recovery/node/endorsement",
               Map.put(posted, "owner_sign_pkey", stranger_key)
             )
             |> json_response(403)

    assert %{"status" => "endorsed"} ==
             conn
             |> post("/recovery/node/endorsement", endorsement(owner, atomized(draft)))
             |> json_response(200)
  end

  test "without the owner's vouch chat forwards no endorsement, deposit or release",
       %{conn: conn, owner: owner} do
    draft = conn |> get("/recovery/node/endorsement/draft") |> json_response(200)
    assert draft["key_witness_bot"]["user_hash"] == KeyWitnessBot.user_hash()
    body = endorsement(owner, atomized(draft))
    conn |> post("/recovery/node/endorsement", body) |> json_response(200)
    assert %{"operator_sig" => "" <> _} = conn |> get("/recovery/node/info") |> json_response(200)

    revoke_witness(owner)
    down = %{"error" => "not_running", "reason" => "witness_not_vouched"}
    id = secret_id()

    assert down == conn |> post("/recovery/node/shares", %{}) |> json_response(503)
    assert down == conn |> post("/recovery/node/shares/#{id}/release", %{}) |> json_response(503)
    assert down == conn |> get("/recovery/node/info") |> json_response(503)

    assert %{"error" => "witness_not_vouched"} ==
             conn |> post("/recovery/node/endorsement", body) |> json_response(403)

    assert %{"error" => "not_held"} ==
             conn |> get("/recovery/node/shares/#{id}") |> json_response(404)
  end

  defp atomized(draft), do: %{id: draft["id"], chain: draft["chain"], contract: draft["contract"]}

  test "a node that does not answer is unreachable", %{conn: conn} do
    stop_supervised!(Listener)

    log =
      capture_log(fn ->
        assert %{"error" => "not_running", "reason" => "unreachable"} ==
                 conn |> get("/recovery/node/health") |> json_response(503)
      end)

    assert log =~ "did not answer :health"
  end
end
