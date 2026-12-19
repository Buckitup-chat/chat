defmodule ChatWeb.ReviewBotStartTest do
  @moduledoc "POST /r/api/bot/start: the origin starts its bot with the bot's identity."
  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase

  import Chat.Test.ReviewBotFixtures
  import Ecto.Query

  alias Chat.Challenge
  alias Chat.Data.Schemas.OriginBot
  alias Chat.Data.User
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

  defp body(ctx, opts \\ []) do
    identity = Keyword.get(opts, :identity, ctx.bot_identity)
    signer = Keyword.get(opts, :signer, ctx.origin_identity)
    {challenge_id, challenge} = Challenge.store()

    %{
      "bot_hash" => ctx.bot_hash,
      "identity_b64" => identity |> Identity.encode() |> Base.encode64(),
      "auth_token" => @token,
      "auth" => %{
        "challenge_id" => challenge_id,
        "signature" => challenge |> EnigmaPq.sign(signer.sign_skey) |> b64()
      }
    }
  end

  defp start_bot(ctx, body) do
    ctx.conn
    |> put_req_header("content-type", "application/json")
    |> post("/r/api/bot/start", Jason.encode!(body))
  end
end
