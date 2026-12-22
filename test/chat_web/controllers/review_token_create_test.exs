defmodule ChatWeb.ReviewTokenCreateTest do
  use ChatWeb.ConnCase, async: true
  import Support.Rewire

  defmodule CreatorOk do
    def create(_bot_hash, _origin_order_hash), do: {:ok, "AAAABBBBCCCCDDDDEEEEFFFFGGGG1234"}
  end

  defmodule CreatorEcho do
    def create(_bot_hash, origin_order_hash), do: {:ok, origin_order_hash}
  end

  defmodule CreatorRecord do
    def create(_bot_hash, origin_order_hash) do
      send(self(), {:token_created, origin_order_hash})
      {:ok, "AAAABBBBCCCCDDDDEEEEFFFFGGGG1234"}
    end
  end

  defmodule CreatorNoVouch do
    def create(_bot_hash, _origin_order_hash), do: {:error, :no_live_vouch}
  end

  defmodule WorkerOk do
    def running?(_bot_hash), do: true
    def info(_bot_hash), do: %{bot_hash: "u_bot", origin_hash: "origin_ok"}
    def verify_auth(_bot_hash, "valid-bearer"), do: :ok
    def verify_auth(_bot_hash, _bearer), do: {:error, :invalid_auth_token}
  end

  defmodule WorkerNoAuthConfigured do
    def running?(_bot_hash), do: true
    def info(_bot_hash), do: %{bot_hash: "u_bot", origin_hash: "origin_no_auth"}
    def verify_auth(_bot_hash, _bearer), do: {:error, :no_auth_token_configured}
  end

  defmodule WorkerNotRunning do
    def running?(_bot_hash), do: false
    def info(_bot_hash), do: %{bot_hash: "u_ghost", origin_hash: "origin_ghost"}
    def verify_auth(_bot_hash, _bearer), do: {:error, :invalid_auth_token}
  end

  defmodule WorkerStub do
    def running?(a1), do: Process.get({:mock, :Worker}).running?(a1)
    def info(a1), do: Process.get({:mock, :Worker}).info(a1)
    def verify_auth(a1, a2), do: Process.get({:mock, :Worker}).verify_auth(a1, a2)
  end

  defmodule RunnerLive do
    def ensure_live(_bot_hash), do: :ok
  end

  defmodule TokenCreatorStub do
    def create(a1, a2), do: Process.get({:mock, :TokenCreator}).create(a1, a2)
  end

  @order_hash "org_ord_" <> String.duplicate("ab", 64)

  # One rewire per file: Rewire names each rewired module <Target>.R<random 0..10_000>
  # at compile time, so many rewires of one target collide and overwrite each other.
  rewire(ChatWeb.ReviewTokenController,
    Worker: WorkerStub,
    TokenCreator: TokenCreatorStub,
    Runner: RunnerLive,
    as: Controller
  )

  describe "POST /r/api/token/create" do
    test "returns nonce and url on success with correct bearer", %{conn: conn} do
      controller =
        with_mocks(Worker: WorkerOk, TokenCreator: CreatorOk)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer valid-bearer")
        |> controller.create(%{"bot_hash" => "u_bot", "origin_order_hash" => @order_hash})

      assert %{"nonce" => nonce, "url" => url} = json_response(conn, 200)
      assert nonce == "AAAABBBBCCCCDDDDEEEEFFFFGGGG1234"
      assert url =~ "/r/#{nonce}"
    end

    test "returns 400 for an origin_order_hash not in the server's format", %{conn: conn} do
      controller = with_mocks(Worker: WorkerOk, TokenCreator: CreatorOk)

      conn =
        conn
        |> put_req_header("authorization", "Bearer valid-bearer")
        |> controller.create(%{"bot_hash" => "u_bot", "origin_order_hash" => "order-42"})

      assert %{"error" => "Malformed origin_order_hash"} =
               json_response(conn, 400)
    end

    test "passes the order hash on lowercased", %{conn: conn} do
      controller = with_mocks(Worker: WorkerOk, TokenCreator: CreatorEcho)
      hash = "org_ord_" <> String.duplicate("AB", 64)

      conn =
        conn
        |> put_req_header("authorization", "Bearer valid-bearer")
        |> controller.create(%{"bot_hash" => "u_bot", "origin_order_hash" => hash})

      assert json_response(conn, 200)["nonce"] == String.downcase(hash)
    end

    test "returns 400 and creates nothing without origin_order_hash (no reusable links)",
         %{conn: conn} do
      controller = with_mocks(Worker: WorkerOk, TokenCreator: CreatorRecord)

      for params <- [
            %{"bot_hash" => "u_bot"},
            %{"bot_hash" => "u_bot", "origin_order_hash" => nil}
          ] do
        resp =
          conn
          |> put_req_header("content-type", "application/json")
          |> put_req_header("authorization", "Bearer valid-bearer")
          |> controller.create(params)

        assert %{"error" => "origin_order_hash is required"} = json_response(resp, 400)
      end

      refute_received {:token_created, _origin_order_hash}
    end

    test "returns 401 when bearer is missing", %{conn: conn} do
      controller = with_mocks(Worker: WorkerOk)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.create(%{"bot_hash" => "u_bot", "origin_order_hash" => @order_hash})

      assert %{"error" => "Missing Authorization header"} = json_response(conn, 401)
    end

    test "returns 403 when bearer is wrong", %{conn: conn} do
      controller = with_mocks(Worker: WorkerOk)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer wrong-bearer")
        |> controller.create(%{"bot_hash" => "u_bot", "origin_order_hash" => @order_hash})

      assert %{"error" => "Invalid auth token"} = json_response(conn, 403)
    end

    test "returns 403 when no auth token configured for the bot", %{conn: conn} do
      controller = with_mocks(Worker: WorkerNoAuthConfigured)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer anything")
        |> controller.create(%{"bot_hash" => "u_bot", "origin_order_hash" => @order_hash})

      assert %{"error" => "No auth token configured for this origin"} = json_response(conn, 403)
    end

    test "returns 404 when bot not running", %{conn: conn} do
      controller = with_mocks(Worker: WorkerNotRunning)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer anything")
        |> controller.create(%{"bot_hash" => "u_ghost", "origin_order_hash" => @order_hash})

      assert %{"error" => "Bot not running"} = json_response(conn, 404)
    end

    test "returns 403 when no live vouch", %{conn: conn} do
      controller =
        with_mocks(Worker: WorkerOk, TokenCreator: CreatorNoVouch)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer valid-bearer")
        |> controller.create(%{"bot_hash" => "u_bot", "origin_order_hash" => @order_hash})

      assert %{"error" => "No live vouch for this bot"} = json_response(conn, 403)
    end
  end

  # Helpers

  defp with_mocks(mocks) do
    Enum.each(mocks, fn {dep, mock} -> Process.put({:mock, dep}, mock) end)
    Controller
  end
end
