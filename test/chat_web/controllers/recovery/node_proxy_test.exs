defmodule ChatWeb.Recovery.NodeProxyTest do
  @moduledoc """
  Chat as `proxy`: `/recovery/node/*` reaches the node over HTTP on localhost
  (`Custodian.Remote` → `Custodian.Listener`). The node here runs in the test
  VM behind a real listener. Not async: the node and the config are one per VM.
  """

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryDepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryReleaseFixtures
  import ExUnit.CaptureLog

  alias Chat.Test.RecoveryChain
  alias Custodian.Listener

  setup :allow_node

  setup do
    # The listener's processes read the chain stub too
    Req.Test.set_req_test_to_shared()
    Application.put_env(:chat, Custodian.Chain, rpc_opts: RecoveryChain.rpc_opts())

    on_exit(fn ->
      Application.delete_env(:chat, Custodian.Chain)
      Req.Test.set_req_test_to_private()
    end)

    start_supervised!(Custodian.Supervisor)
    await_node()
    start_supervised!({Listener, port: 0})
    configure_node(%{node_mode: :proxy, node_url: "http://127.0.0.1:#{Listener.port()}"})

    :ok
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

  test "the owner's endorsement goes through, a posted owner is chat's", %{conn: conn} do
    owner = create_owner()
    draft = conn |> get("/recovery/node/endorsement/draft") |> json_response(200)
    assert %{"url_candidates" => [], "current" => nil} = draft

    stranger = create_account("Stranger")
    posted = draft |> atomized() |> then(&endorsement(stranger, &1))

    # The stranger names itself as the owner: the proxy puts chat's owner in place
    assert %{"error" => "not_owner"} ==
             conn
             |> post("/recovery/node/endorsement", Map.put(posted, "owner", owner_of(stranger)))
             |> json_response(403)

    assert %{"status" => "endorsed"} ==
             conn
             |> post("/recovery/node/endorsement", endorsement(owner, atomized(draft)))
             |> json_response(200)
  end

  defp atomized(draft), do: %{id: draft["id"], chain: draft["chain"], contract: draft["contract"]}

  defp owner_of(account),
    do: %{"user_hash" => account.user_hash, "sign_pkey" => Base.encode64(account.sign_pkey)}

  test "a node that does not answer is unreachable", %{conn: conn} do
    stop_supervised!(Listener)

    log =
      capture_log(fn ->
        assert %{"error" => "not_running", "reason" => "unreachable"} ==
                 conn |> get("/recovery/node/health") |> json_response(503)
      end)

    assert log =~ "did not answer :health"
  end

  test "the listener refuses what is not an operation" do
    url = "http://127.0.0.1:#{Listener.port()}/call"

    for body <- [%{op: "drop", args: %{}}, %{op: "health"}, %{op: "health", args: []}] do
      assert %{status: 400} = Req.post!(url, json: body, retry: false)
    end
  end
end
