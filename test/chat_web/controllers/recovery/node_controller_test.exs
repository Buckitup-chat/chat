defmodule ChatWeb.Recovery.NodeControllerTest do
  @moduledoc "Not async: the node is one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false
  import Support.Rewire

  alias Chat.AdminDb
  alias Custodian.Api

  defmodule OfflineMock do
    def call(_op, _args), do: {:error, :not_running, :offline}
  end

  rewire(ChatWeb.Recovery.NodeController, [{Custodian, OfflineMock}, as: OfflineNodeController])

  @node_routes [
    {:get, "/recovery/node/health"},
    {:get, "/recovery/node/info"},
    {:post, "/recovery/node/shares"},
    {:get, "/recovery/node/shares/0x01"},
    {:post, "/recovery/node/shares/0x01/release"}
  ]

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

  describe "with the node running" do
    setup do
      delete_key()
      on_exit(&delete_key/0)

      start_supervised!(Custodian.Supervisor)
      # Answers once the store is checked
      :sys.get_state(Api)
      :ok
    end

    # AdminDB is shared by all tests and not rolled back
    defp delete_key, do: CubDB.delete(AdminDb.db(), :recovery_node_key)

    test "health answers 200", %{conn: conn} do
      assert %{"nodeId" => "n_" <> _, "secrets" => 0} =
               conn |> get("/recovery/node/health") |> json_response(200)
    end

    test "what the node cannot do yet answers 501", %{conn: conn} do
      for {method, path} <- @node_routes, path != "/recovery/node/health" do
        assert %{"error" => "not_implemented"} ==
                 conn |> request(method, path) |> json_response(501)
      end
    end
  end

  # Helpers

  defp request(conn, method, path) do
    conn = put_req_header(conn, "origin", "https://elsewhere.example")

    case method do
      :get -> get(conn, path)
      :post -> conn |> put_req_header("content-type", "application/json") |> post(path, "{}")
    end
  end
end
