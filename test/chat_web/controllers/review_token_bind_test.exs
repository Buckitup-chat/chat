defmodule ChatWeb.ReviewTokenBindTest do
  use ChatWeb.ConnCase, async: true
  import ExUnit.CaptureLog
  import Support.Rewire

  defmodule PopOk do
    def context(_params), do: {:ok, %{challenge: "test_challenge", signature: "test_sig"}}
  end

  defmodule PopMissing do
    def context(_params), do: {:error, {:unauthorized, "Missing user PoP auth"}}
  end

  defmodule BinderOrderLinked do
    def bind(_nonce, _user_hash, _pop), do: {:ok, "bound_nonce_order"}
  end

  defmodule BinderReusable do
    def bind(_nonce, _user_hash, _pop), do: {:ok, "bound_nonce_reusable"}
  end

  defmodule BinderTokenNotFound do
    def bind(_nonce, _user_hash, _pop), do: {:error, :token_not_found}
  end

  defmodule BinderTokenDeleted do
    def bind(_nonce, _user_hash, _pop), do: {:error, :token_deleted}
  end

  defmodule BinderNotInvitation do
    def bind(_nonce, _user_hash, _pop), do: {:error, :token_not_invitation}
  end

  defmodule BinderAlreadyBound do
    def bind(_nonce, _user_hash, _pop), do: {:error, :token_already_bound}
  end

  defmodule BinderReviewerNotFound do
    def bind(_nonce, _user_hash, _pop), do: {:error, :reviewer_not_found}
  end

  defmodule BinderInvalidPop do
    def bind(_nonce, _user_hash, _pop), do: {:error, :invalid_pop}
  end

  defmodule BinderBotNotRunning do
    def bind(_nonce, _user_hash, _pop), do: {:error, :bot_not_running}
  end

  defmodule BinderNoOriginVouch do
    def bind(_nonce, _user_hash, _pop), do: {:error, :no_bot_origin_vouch}
  end

  defmodule BinderNoDeviceVouch do
    def bind(_nonce, _user_hash, _pop), do: {:error, :no_bot_device_vouch}
  end

  defmodule BinderBroken do
    def bind(_nonce, _user_hash, _pop), do: {:error, {:db_down, "internal detail"}}
  end

  defmodule IngestPopStub do
    def context(a1), do: Process.get({:mock, :IngestPop}).context(a1)
  end

  defmodule TokenBinderStub do
    def bind(a1, a2, a3), do: Process.get({:mock, :TokenBinder}).bind(a1, a2, a3)
  end

  # One rewire per file: Rewire names each rewired module <Target>.R<random 0..10_000>
  # at compile time, so many rewires of one target collide and overwrite each other.
  rewire(ChatWeb.ReviewTokenController,
    IngestPop: IngestPopStub,
    TokenBinder: TokenBinderStub,
    as: Controller
  )

  setup %{conn: conn} do
    %{conn: %{conn | remote_ip: unique_ip()}}
  end

  defp unique_ip do
    n = System.unique_integer([:positive])
    {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}
  end

  defp bind_params(overrides \\ %{}) do
    Map.merge(
      %{
        "nonce" => "test_nonce",
        "user_hash" => "u_reviewer_#{System.unique_integer([:positive])}",
        "auth" => %{"challenge_id" => "ch_1", "signature" => "c2ln"}
      },
      overrides
    )
  end

  describe "POST /r/api/token/bind" do
    test "returns nonce and url on order-linked bind", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderOrderLinked)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"nonce" => "bound_nonce_order", "url" => url} = json_response(conn, 200)
      assert url =~ "/r/bound_nonce_order"
    end

    test "returns new nonce on reusable bind", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderReusable)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"nonce" => "bound_nonce_reusable", "url" => url} = json_response(conn, 200)
      assert url =~ "/r/bound_nonce_reusable"
    end

    test "returns 401 when PoP is missing", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopMissing, TokenBinder: BinderOrderLinked)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Missing user PoP auth"} = json_response(conn, 401)
    end

    test "returns 404 when token not found", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderTokenNotFound)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Token not found"} = json_response(conn, 404)
    end

    test "returns 410 when token deleted", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderTokenDeleted)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Token has been deleted"} = json_response(conn, 410)
    end

    test "returns 409 for a bound copy", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderNotInvitation)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Token is a bound copy, not an invitation"} = json_response(conn, 409)
    end

    test "returns 409 for a token bound to another user", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderAlreadyBound)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Token is already bound to another user"} = json_response(conn, 409)
    end

    test "returns 404 when reviewer not found", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderReviewerNotFound)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Reviewer identity not found"} = json_response(conn, 404)
    end

    test "returns 401 when PoP is invalid", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderInvalidPop)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Invalid proof of possession"} = json_response(conn, 401)
    end

    test "returns 503 when bot not running", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderBotNotRunning)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Review bot not running"} = json_response(conn, 503)
    end

    test "returns 403 when bot lacks origin vouch", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderNoOriginVouch)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Bot lacks origin vouch"} = json_response(conn, 403)
    end

    test "returns 403 when bot lacks device vouch", %{conn: conn} do
      controller =
        with_mocks(IngestPop: PopOk, TokenBinder: BinderNoDeviceVouch)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> controller.bind(bind_params())

      assert %{"error" => "Bot lacks device vouch"} = json_response(conn, 403)
    end

    test "answers an unexpected failure with 422 and keeps the reason in the log", %{conn: conn} do
      controller = with_mocks(IngestPop: PopOk, TokenBinder: BinderBroken)

      log =
        capture_log(fn ->
          conn = controller.bind(conn, bind_params())

          assert json_response(conn, 422) == %{"error" => "Cannot bind the token"}
        end)

      assert log =~ "internal detail"
    end
  end

  # Helpers

  defp with_mocks(mocks) do
    Enum.each(mocks, fn {dep, mock} -> Process.put({:mock, dep}, mock) end)
    Controller
  end
end
