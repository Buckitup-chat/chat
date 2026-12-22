defmodule ChatWeb.ReviewBotStartTest do
  @moduledoc "POST /r/api/bot/start: the origin starts its bot with the bot's identity sealed for the server."
  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase

  import Chat.Test.ReviewBotFixtures
  import Ecto.Query

  alias Chat.Challenge
  alias Chat.Data.Schemas.OriginBot
  alias Chat.Data.User
  alias Chat.Pq.ServerIdentity
  alias Chat.Repo
  alias Chat.ReviewBot.Identity
  alias Chat.ReviewBot.Runner
  alias Chat.ReviewBot.Worker
  alias Phoenix.Sync.Sandbox

  @token "origin-bearer-token-5678"

  setup %{conn: conn} do
    :ets.delete_all_objects(:buckitup_deferred_records)
    start_bot_registry!()

    ctx = setup_origin_with_bot()
    on_exit(fn -> Runner.forget(ctx.bot_hash) end)
    Map.put(ctx, :conn, Sandbox.init_test_session(conn, Chat.Repo))
  end

  test "starts the bot with the given bearer token", ctx do
    assert %{"status" => "started"} = ctx |> start_bot(body(ctx)) |> json_response(200)

    assert Worker.running?(ctx.bot_hash)
    assert Worker.info(ctx.bot_hash).origin_hash == ctx.origin_hash
    assert :ok = Worker.verify_auth(ctx.bot_hash, @token)
  end

  test "already running is ok", ctx do
    ctx |> start_bot(body(ctx)) |> json_response(200)

    assert %{"status" => "already_running"} =
             ctx |> start_bot(body(ctx)) |> json_response(200)
  end

  test "refuses a PoP not by the origin", ctx do
    body = body(ctx, signer: ctx.bot_identity)

    assert ctx |> start_bot(body) |> json_response(401)
    refute Worker.running?(ctx.bot_hash)
  end

  test "refuses an identity that is not the bot's", ctx do
    other = User.generate_pq_identity("NotTheBot")
    body = body(ctx, identity: other)

    assert %{"error" => "Identity does not match bot_hash"} =
             ctx |> start_bot(body) |> json_response(422)

    refute Worker.running?(ctx.bot_hash)
  end

  test "refuses an unknown bot", ctx do
    body = %{body(ctx) | "bot_hash" => User.extract_pq_card(ctx.reviewer).user_hash}

    assert ctx |> start_bot(body) |> json_response(404)
  end

  test "refuses a deleted bot", ctx do
    from(b in OriginBot, where: b.bot_hash == ^ctx.bot_hash)
    |> Repo.update_all(set: [deleted_flag: true])

    assert ctx |> start_bot(body(ctx)) |> json_response(410)
    refute Worker.running?(ctx.bot_hash)
  end

  test "refuses a malformed bot_hash with 400", ctx do
    assert %{"error" => _} =
             ctx |> start_bot(%{body(ctx) | "bot_hash" => "not-a-hash"}) |> json_response(400)
  end

  test "refuses a plain identity: the sealed fields are required", ctx do
    body =
      ctx
      |> body()
      |> Map.drop(["secret_b64", "encrypted_identity_b64"])
      |> Map.put("identity_b64", ctx.bot_identity |> Identity.encode() |> Base.encode64())

    assert ctx |> start_bot(body) |> json_response(400)
    refute Worker.running?(ctx.bot_hash)
  end

  test "refuses an identity not sealed for this server", ctx do
    other = EnigmaPq.generate_identity()
    body = body(ctx, server_crypt_pkey: other.crypt_pkey)

    assert %{"error" => "Invalid bot identity"} = ctx |> start_bot(body) |> json_response(422)
    refute Worker.running?(ctx.bot_hash)
  end

  # The origin's PoP is checked before the identity is opened
  test "a bad PoP is refused before a bad identity", ctx do
    other = EnigmaPq.generate_identity()
    body = body(ctx, signer: ctx.bot_identity, server_crypt_pkey: other.crypt_pkey)

    assert ctx |> start_bot(body) |> json_response(401)
  end

  test "starts without an auth token", ctx do
    assert %{"status" => "started"} =
             ctx |> start_bot(body(ctx, token: nil)) |> json_response(200)

    assert {:error, :no_auth_token_configured} = Worker.verify_auth(ctx.bot_hash, @token)
  end

  test "refuses half an auth token pair with 400", ctx do
    body = ctx |> body() |> Map.delete("encrypted_auth_token_b64")

    assert ctx |> start_bot(body) |> json_response(400)
    refute Worker.running?(ctx.bot_hash)
  end

  test "refuses a sealed field that is not a string with 400", ctx do
    body = %{body(ctx) | "secret_b64" => 42}

    assert ctx |> start_bot(body) |> json_response(400)
  end

  test "refuses a request without the origin PoP with 401", ctx do
    body = ctx |> body() |> Map.delete("auth")

    assert %{"error" => "Missing user PoP auth"} = ctx |> start_bot(body) |> json_response(401)
    refute Worker.running?(ctx.bot_hash)
  end

  test "limits bot/start per client IP with 429 and retry_after", ctx do
    conn = %{ctx.conn | remote_ip: unique_ip()}
    body = %{body(ctx) | "bot_hash" => "not-a-hash"}

    for _ <- 1..10, do: assert(conn |> post_start(body) |> json_response(400))
    limited = post_start(conn, body)

    assert %{"retry_after" => after_s} = json_response(limited, 429)
    assert get_resp_header(limited, "retry-after") == [Integer.to_string(after_s)]
  end

  test "secret params are filtered from logs" do
    params = %{
      "secret_b64" => "s",
      "encrypted_identity_b64" => "i",
      "auth_token_secret_b64" => "t",
      "encrypted_auth_token_b64" => "e",
      "identity_b64" => "p",
      "auth_token" => "b"
    }

    assert params |> Phoenix.Logger.filter_values() |> Map.values() |> Enum.uniq() == [
             "[FILTERED]"
           ]
  end

  test "device_identity publishes the server's crypt_pkey, signed by its sign_pkey", ctx do
    %{"sync_bot" => bot} = ctx.conn |> get("/electric/v1/device_identity") |> json_response(200)

    crypt_pkey = Base.decode64!(bot["crypt_pkey"], padding: false)
    sign_pkey = Base.decode64!(bot["sign_pkey"], padding: false)

    assert crypt_pkey == ServerIdentity.get().crypt_pkey

    assert EnigmaPq.verify(
             crypt_pkey,
             Base.decode64!(bot["crypt_pkey_sign_b64"], padding: false),
             sign_pkey
           )
  end

  defp body(ctx, opts \\ []) do
    identity = Keyword.get(opts, :identity, ctx.bot_identity)
    signer = Keyword.get(opts, :signer, ctx.origin_identity)
    server_crypt_pkey = Keyword.get(opts, :server_crypt_pkey, ServerIdentity.get().crypt_pkey)
    token = Keyword.get(opts, :token, @token)
    sealed = Identity.seal_for_server(identity, token, server_crypt_pkey)
    {challenge_id, challenge} = Challenge.store()

    %{
      "bot_hash" => ctx.bot_hash,
      "secret_b64" => b64(sealed.secret),
      "encrypted_identity_b64" => b64(sealed.encrypted_identity),
      "auth_token_secret_b64" => maybe_b64(sealed.auth_token_secret),
      "encrypted_auth_token_b64" => maybe_b64(sealed.encrypted_auth_token),
      "auth" => %{
        "challenge_id" => challenge_id,
        "signature" => challenge |> EnigmaPq.sign(signer.sign_skey) |> b64()
      }
    }
  end

  defp maybe_b64(nil), do: nil
  defp maybe_b64(bin), do: b64(bin)

  defp start_bot(ctx, body), do: post_start(%{ctx.conn | remote_ip: unique_ip()}, body)

  defp post_start(conn, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/r/api/bot/start", Jason.encode!(body))
  end
end
