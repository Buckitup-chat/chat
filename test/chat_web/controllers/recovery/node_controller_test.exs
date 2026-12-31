defmodule ChatWeb.Recovery.NodeControllerTest do
  @moduledoc "Not async: the node is one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Custodian.Test.DepositFixtures,
    only: [deposit_request: 2, deposit_request: 3, deposit_request: 4, stub_secret: 1]

  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryWitnessFixtures
  import Custodian.Test.ReleaseFixtures
  import Support.Rewire

  alias ChatSupport.Mocks.Custodian.RaisingHoldingsMock
  alias ChatSupport.Mocks.Custodian.RaisingStoreMock
  alias Custodian.KeyStore

  defmodule OfflineMock do
    def call(_op, _args), do: {:error, :not_running, :offline}
  end

  rewire(Custodian.Request, [{Custodian.Store, RaisingStoreMock}, as: StoreDownRequest])
  rewire(Custodian.Release, [{Custodian.Request, StoreDownRequest}, as: StoreDownRelease])
  rewire(Custodian.Release, [{Custodian.Holdings, RaisingHoldingsMock}, as: HoldingsDownRelease])

  defmodule StoreDownMock do
    def call(:release, args), do: StoreDownRelease.release(args, KeyStore.id(), [])
    def call(:holding, args), do: HoldingsDownRelease.holding(args, [])
  end

  rewire(ChatWeb.Recovery.NodeController, [
    {Chat.Recovery.Node, OfflineMock},
    as: OfflineNodeController
  ])

  rewire(ChatWeb.Recovery.NodeController, [
    {Chat.Recovery.Node, StoreDownMock},
    as: StoreDownController
  ])

  @node_routes [
    {:get, "/recovery/node/health"},
    {:post, "/recovery/node/shares"},
    {:get, "/recovery/node/shares/0x01"},
    {:post, "/recovery/node/shares/0x01/release"}
  ]

  setup :allow_node

  test "with no node running every route answers 503 and why, to any origin", %{conn: conn} do
    for {method, path} <- @node_routes do
      response = request(conn, method, path)

      assert %{"error" => "not_running", "reason" => "not_endorsed"} ==
               json_response(response, 503)

      assert ["*"] == get_resp_header(response, "access-control-allow-origin")
    end
  end

  test "an offline device says so", %{conn: conn} do
    response = OfflineNodeController.info(conn, %{})

    assert %{"error" => "not_running", "reason" => "offline"} == json_response(response, 503)
  end

  test "a store that raises answers 503 store_unavailable, not 500", %{conn: conn} do
    KeyStore.load_or_create()
    id = secret_id()
    unavailable = %{"error" => "not_running", "reason" => "store_unavailable"}

    assert unavailable ==
             conn
             |> StoreDownController.release(release_request(wallet(), id))
             |> json_response(503)

    assert unavailable == conn |> StoreDownController.holding(%{"id" => id}) |> json_response(503)
  end

  describe "with the node running" do
    setup do
      stub_node_chain()
      vouch_for_witness(create_owner())
      start_supervised!(Custodian.Supervisor)
      await_node()
      :ok
    end

    test "health answers 200", %{conn: conn} do
      assert %{"nodeId" => "n_" <> _, "secrets" => 0} =
               conn |> get("/recovery/node/health") |> json_response(200)
    end

    test "the largest share there may be fits the limit of a body", %{conn: conn} do
      owner = wallet()
      stub_secret(owner: owner)
      body = owner |> deposit_request(secret_id(), String.duplicate("s", 8192)) |> Jason.encode!()

      assert %{"ok" => true} =
               conn
               |> put_req_header("content-type", "application/json")
               |> post("/recovery/node/shares", body)
               |> json_response(200)
    end

    test "a deposit is held, and its refusals answer 400, 401, 409 and 503", %{conn: conn} do
      owner = wallet()
      id = secret_id()

      stub_secret(owner: owner)
      assert %{"ok" => true, "staged" => false} = post_deposit(conn, owner, id, 200)
      assert %{"version" => 1} == conn |> get("/recovery/node/shares/#{id}") |> json_response(200)

      assert %{"error" => "owner_mismatch"} == post_deposit(conn, wallet(), id, 401)

      stub_secret(owner: owner, round_state: 2)
      assert %{"error" => "recovery_in_progress"} == post_deposit(conn, owner, id, 409)

      foreign = deposit_request(owner, id, "s", %{share_ecies: "00"})

      assert %{"error" => "undecryptable"} ==
               conn |> post("/recovery/node/shares", foreign) |> json_response(400)

      stub_secret(head: rpc_down())

      assert %{"error" => "not_running", "reason" => "chain_unreachable"} ==
               post_deposit(conn, owner, id, 503)
    end

    test "a deposit nonce spent before the node stops is refused after it", %{conn: conn} do
      owner = wallet()
      id = secret_id()
      stub_secret(owner: owner)
      request = deposit_request(owner, id)

      conn |> post("/recovery/node/shares", request) |> json_response(200)

      stop_supervised!(Custodian.Supervisor)
      start_supervised!(Custodian.Supervisor)
      await_node()

      assert %{"error" => "nonce_used"} ==
               conn |> post("/recovery/node/shares", request) |> json_response(401)
    end

    test "a claim over the caps on staged claims answers 429", %{conn: conn} do
      id = secret_id()
      stub_secret(owner: nil)
      for _ <- 1..8, do: stage_share(id, wallet())

      assert %{"error" => "too_many_claims"} == post_deposit(conn, wallet(), id, 429)
    end

    test "a holding check answers the version, 404 for none and 400 for a bad id", %{conn: conn} do
      id = secret_id()
      hold_share(id, wallet())

      assert %{"version" => 1} == conn |> get("/recovery/node/shares/#{id}") |> json_response(200)

      assert %{"error" => "not_held"} ==
               conn |> get("/recovery/node/shares/#{secret_id()}") |> json_response(404)

      assert %{"error" => "malformed"} ==
               conn |> get("/recovery/node/shares/0x01") |> json_response(400)
    end

    test "a release answers the encrypted share, 403 before canDecrypt, 503 without a chain",
         %{conn: conn} do
      candidate = wallet()
      id = secret_id()
      hold_share(id, candidate)

      stub_contract(can_decrypt: true)
      assert %{"share_ecies" => share_ecies} = post_release(conn, candidate, id, 200)
      assert {:ok, "the-share"} = open_release(share_ecies, candidate)

      stub_contract(can_decrypt: false)
      assert %{"error" => "not_allowed"} == post_release(conn, candidate, id, 403)

      stub_contract(can_decrypt: rpc_down())

      assert %{"error" => "not_running", "reason" => "chain_unreachable"} ==
               post_release(conn, candidate, id, 503)
    end

    test "a replayed release request answers 401", %{conn: conn} do
      candidate = wallet()
      id = secret_id()
      hold_share(id, candidate)
      stub_contract(can_decrypt: true)
      request = release_request(candidate, id)

      conn |> post("/recovery/node/shares/#{id}/release", request) |> json_response(200)

      assert %{"error" => "nonce_used"} ==
               conn |> post("/recovery/node/shares/#{id}/release", request) |> json_response(401)
    end
  end

  # Helpers

  defp post_deposit(conn, depositor, id, status) do
    conn
    |> post("/recovery/node/shares", deposit_request(depositor, id))
    |> json_response(status)
  end

  defp post_release(conn, candidate, id, status) do
    conn
    |> post("/recovery/node/shares/#{id}/release", release_request(candidate, id))
    |> json_response(status)
  end

  defp request(conn, method, path) do
    conn = put_req_header(conn, "origin", "https://elsewhere.example")

    case method do
      :get -> get(conn, path)
      :post -> conn |> put_req_header("content-type", "application/json") |> post(path, "{}")
    end
  end
end
