defmodule ChatWeb.ReviewTokenBindRateLimitTest do
  @moduledoc "POST /r/api/token/bind: per-IP and per-user limits, and who counts as the client."
  # Sets :trusted_proxies in the application env
  use ChatWeb.ConnCase, async: false
  import Support.Rewire

  defmodule PopOk do
    def context(_params), do: {:ok, %{challenge: "test_challenge", signature: "test_sig"}}
  end

  defmodule PopMissing do
    def context(_params), do: {:error, {:unauthorized, "Missing user PoP auth"}}
  end

  defmodule BinderReusable do
    def bind(_nonce, _user_hash, _pop), do: {:ok, "bound_nonce_reusable"}
  end

  defmodule IngestPopStub do
    def context(a1), do: Process.get({:mock, :IngestPop}).context(a1)
  end

  defmodule TokenBinderStub do
    def bind(a1, a2, a3), do: Process.get({:mock, :TokenBinder}).bind(a1, a2, a3)
  end

  rewire(ChatWeb.ReviewTokenController,
    IngestPop: IngestPopStub,
    TokenBinder: TokenBinderStub,
    as: Controller
  )

  @proxy {172, 18, 0, 2}

  setup %{conn: conn} do
    previous = Application.get_env(:chat, :trusted_proxies)
    Application.put_env(:chat, :trusted_proxies, ["172.18.0.2"])
    on_exit(fn -> restore_env(previous) end)

    %{
      conn: %{conn | remote_ip: unique_ip()},
      controller: with_mocks(IngestPop: PopOk, TokenBinder: BinderReusable)
    }
  end

  test "returns 429 with retry-after when one IP exceeds the limit", ctx do
    for _ <- 1..10, do: assert(%{"nonce" => _} = ctx |> bind(ctx.conn) |> json_response(200))

    limited = bind(ctx, ctx.conn)

    assert %{"error" => "Too many requests", "retry_after" => after_s} =
             json_response(limited, 429)

    assert [retry_after] = get_resp_header(limited, "retry-after")
    assert String.to_integer(retry_after) == after_s and after_s >= 1
  end

  test "returns 429 when one user_hash exceeds the limit across IPs", ctx do
    params = bind_params(%{"user_hash" => "u_rl_#{System.unique_integer([:positive])}"})
    bind_from_new_ip = fn -> bind(ctx, %{build_conn() | remote_ip: unique_ip()}, params) end

    for _ <- 1..10, do: assert(%{"nonce" => _} = json_response(bind_from_new_ip.(), 200))

    assert %{"error" => "Too many requests"} = json_response(bind_from_new_ip.(), 429)
  end

  test "behind a trusted proxy, limits each forwarded client, not the proxy", ctx do
    for _ <- 1..11 do
      conn = %{build_conn() | remote_ip: @proxy} |> forwarded_for(unique_public_ip())
      assert %{"nonce" => _} = ctx |> bind(conn) |> json_response(200)
    end
  end

  # A LAN peer is not a proxy: rotating X-Forwarded-For gives it no fresh bucket
  test "a private peer that is not a trusted proxy is limited by its own address", ctx do
    peer = unique_ip()

    for _ <- 1..10 do
      conn = %{build_conn() | remote_ip: peer} |> forwarded_for(unique_public_ip())
      assert %{"nonce" => _} = ctx |> bind(conn) |> json_response(200)
    end

    conn = %{build_conn() | remote_ip: peer} |> forwarded_for(unique_public_ip())
    assert ctx |> bind(conn) |> json_response(429)
  end

  test "exposes retry-after to cross-origin clients", ctx do
    conn = ctx.conn |> put_req_header("origin", "https://origin.example") |> bind_via_router()

    assert [exposed] = get_resp_header(conn, "access-control-expose-headers")
    assert exposed =~ "retry-after"
  end

  test "rejects before PoP check when limited", ctx do
    controller = with_mocks(IngestPop: PopMissing, TokenBinder: BinderReusable)

    for _ <- 1..10, do: assert(json_response(controller.bind(ctx.conn, bind_params()), 401))

    assert %{"error" => "Too many requests"} =
             ctx.conn |> controller.bind(bind_params()) |> json_response(429)
  end

  defp bind(ctx, conn, params \\ bind_params()), do: ctx.controller.bind(conn, params)

  defp bind_via_router(conn) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/r/api/token/bind", Jason.encode!(bind_params()))
  end

  defp forwarded_for(conn, {a, b, c, d}),
    do: put_req_header(conn, "x-forwarded-for", "#{a}.#{b}.#{c}.#{d}")

  defp unique_ip do
    n = System.unique_integer([:positive])
    {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}
  end

  defp unique_public_ip do
    {_, b, c, d} = unique_ip()
    {203, b, c, d}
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

  defp restore_env(nil), do: Application.delete_env(:chat, :trusted_proxies)
  defp restore_env(value), do: Application.put_env(:chat, :trusted_proxies, value)

  defp with_mocks(mocks) do
    Enum.each(mocks, fn {dep, mock} -> Process.put({:mock, dep}, mock) end)
    Controller
  end
end
