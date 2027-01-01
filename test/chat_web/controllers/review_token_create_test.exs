defmodule ChatWeb.ReviewTokenCreateTest do
  use ChatWeb.ConnCase, async: true
  import ExUnit.CaptureLog
  import Support.Rewire

  defmodule CreatorOk do
    def create(_bot_hash, _origin_order_hash), do: {:ok, "AAAABBBBCCCCDDDDEEEEFFFFGGGG1234"}
  end

  defmodule CreatorEcho do
    def create(_bot_hash, origin_order_hash), do: {:ok, origin_order_hash}
  end

  defmodule CreatorNoVouch do
    def create(_bot_hash, _origin_order_hash), do: {:error, :no_live_vouch}
  end

  defmodule CreatorBroken do
    def create(_bot_hash, _origin_order_hash), do: {:error, {:db_down, "internal detail"}}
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

  defmodule WorkerOwnOrigin do
    def running?(_bot_hash), do: true
    def info(bot_hash), do: %{bot_hash: bot_hash, origin_hash: "origin_" <> bot_hash}
    def verify_auth(_bot_hash, _bearer), do: :ok
  end

  defmodule RunnerLive do
    def ensure_live(_bot_hash), do: :ok
  end

  defmodule RunnerDeleted do
    def ensure_live(_bot_hash), do: {:error, :bot_deleted}
  end

  defmodule RunnerStub do
    def ensure_live(a1), do: (Process.get({:mock, :Runner}) || RunnerLive).ensure_live(a1)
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
    Runner: RunnerStub,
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

    test "returns 400 for a missing or blank origin_order_hash, before auth", %{conn: conn} do
      controller = with_mocks(Worker: WorkerOk)

      blank = for hash <- [nil, "", "  "], do: %{"origin_order_hash" => hash}

      for extra <- [%{} | blank] do
        params = Map.put(extra, "bot_hash", "u_bot")

        assert %{"error" => "origin_order_hash is required"} =
                 conn |> controller.create(params) |> json_response(400)
      end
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

    test "returns 410 when the bot has been deleted", %{conn: conn} do
      controller = with_mocks(Worker: WorkerOk, Runner: RunnerDeleted)

      conn = create(conn, controller, "u_bot")

      assert %{"error" => "Bot has been deleted"} = json_response(conn, 410)
    end

    test "answers an unexpected failure with 422 and keeps the reason in the log", %{conn: conn} do
      controller = with_mocks(Worker: WorkerOk, Runner: RunnerLive, TokenCreator: CreatorBroken)

      log =
        capture_log(fn ->
          conn = create(conn, controller, "u_bot")

          assert json_response(conn, 422) == %{"error" => "Cannot create the token"}
        end)

      assert log =~ "internal detail"
    end

    test "returns 429 with retry_after when one origin creates too many tokens", %{conn: conn} do
      controller = with_mocks(Worker: WorkerOwnOrigin, TokenCreator: CreatorOk)
      bot_hash = "u_busy_#{System.unique_integer([:positive])}"

      for _ <- 1..10, do: assert(conn |> create(controller, bot_hash) |> json_response(200))
      limited = create(conn, controller, bot_hash)

      assert %{"retry_after" => after_s} = json_response(limited, 429)
      assert get_resp_header(limited, "retry-after") == [Integer.to_string(after_s)]
    end
  end

  test "answers a CORS preflight with 204", %{conn: conn} do
    assert conn |> options("/r/api/token/create") |> response(204)
  end

  # Helpers

  defp create(conn, controller, bot_hash) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer valid-bearer")
    |> controller.create(%{"bot_hash" => bot_hash, "origin_order_hash" => nil})
  end

  defp with_mocks(mocks) do
    Enum.each(mocks, fn {dep, mock} -> Process.put({:mock, dep}, mock) end)
    Controller
  end
end
