defmodule Chat.ReviewBot.RunnerTest do
  @moduledoc "A started bot's keys are kept in AdminDb sealed for the server; `reconcile/0` starts it again."
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReviewBotFixtures,
    only: [auth_token: 0, seal: 2, setup_origin_with_bot: 0, start_bot_registry!: 0, stop_bot!: 1]

  import Chat.Test.ReviewFixtures, only: [sign_with_hash: 3]
  import ChatWeb.LiveTestHelpers, only: [wait_until: 3]
  import Ecto.Query

  alias Chat.AdminDb
  alias Chat.Data.Schemas.OriginBot
  alias Chat.Data.Types.OriginBotSignHash
  alias Chat.NetworkSynchronization.Electric.ShapeWriter
  alias Chat.Pq.Ingest
  alias Chat.Pq.ServerIdentity
  alias Chat.Repo
  alias Chat.ReviewBot.Identity
  alias Chat.ReviewBot.Runner
  alias Chat.ReviewBot.TokenBinder
  alias Chat.ReviewBot.TokenCreator
  alias Chat.ReviewBot.Worker

  setup do
    :ets.delete_all_objects(:buckitup_deferred_records)
    start_bot_registry!()
    ctx = setup_origin_with_bot()
    on_exit(fn -> Runner.forget(ctx.bot_hash) end)
    ctx
  end

  test "a started bot's keys are kept sealed for the server, never plain", ctx do
    start!(ctx)

    assert %{bot_hash: bot_hash, sealed: sealed} = kept = kept(ctx)
    assert bot_hash == ctx.bot_hash

    refute inspect(kept, limit: :infinity) =~
             inspect(ctx.bot_identity.sign_skey, limit: :infinity)

    assert {:ok, identity, token} = Identity.open_sealed(sealed, ServerIdentity.get().crypt_skey)
    assert identity.sign_skey == ctx.bot_identity.sign_skey
    assert token == auth_token()
  end

  test "reconcile starts a kept bot again", ctx do
    start!(ctx)
    crash!(ctx)

    Runner.reconcile()

    assert Worker.running?(ctx.bot_hash)
    assert :ok = Worker.verify_auth(ctx.bot_hash, auth_token())
  end

  test "reconcile drops a deleted bot and does not start it", ctx do
    start!(ctx)
    crash!(ctx)

    from(b in OriginBot, where: b.bot_hash == ^ctx.bot_hash)
    |> Repo.update_all(set: [deleted_flag: true])

    Runner.reconcile()

    refute Worker.running?(ctx.bot_hash)
    assert kept(ctx) == nil
  end

  test "stop forgets the bot", ctx do
    start!(ctx)

    Runner.stop(ctx.bot_hash)

    assert kept(ctx) == nil
  end

  test "a bot whose row is tombstoned by ingest is stopped before it acts", ctx do
    start!(ctx)
    {:ok, nonce} = TokenCreator.create(ctx.bot_hash)

    assert {:ok, _txid, _changes} =
             Ingest.apply([tombstone(ctx)], Ingest.self_pop(ctx.origin_identity.sign_skey))

    assert {:error, :bot_deleted} =
             TokenBinder.bind(nonce, ctx.reviewer_card.user_hash, pop(ctx.reviewer))

    assert_stopped(ctx)
    assert kept(ctx) == nil
  end

  test "a bot whose row is tombstoned by a peer is stopped before it acts", ctx do
    start!(ctx)

    assert {:ok, _} = ShapeWriter.write(:origin_bot, :update, signed_tombstone(ctx))

    assert {:error, :bot_deleted} = Runner.ensure_live(ctx.bot_hash)
    assert_stopped(ctx)
    assert kept(ctx) == nil
  end

  test "reconcile keeps the keys of a bot whose row is not here yet", ctx do
    start!(ctx)
    crash!(ctx)
    from(b in OriginBot, where: b.bot_hash == ^ctx.bot_hash) |> Repo.delete_all()

    Runner.reconcile()

    refute Worker.running?(ctx.bot_hash)
    assert %{bot_hash: _} = kept(ctx)
  end

  test "a new auth token restarts a running bot with it", ctx do
    start!(ctx)
    {:ok, bot} = Runner.fetch_live_bot(ctx.bot_hash)

    rotated = seal(ctx.bot_identity, "rotated")

    assert {:ok, :restarted} = Runner.start_by_origin(bot, rotated, pop(ctx.origin_identity))
    assert :ok = Worker.verify_auth(ctx.bot_hash, "rotated")
    assert %{sealed: ^rotated} = kept(ctx)

    assert {:ok, :already_running} =
             Runner.start_by_origin(bot, rotated, pop(ctx.origin_identity))
  end

  defp start!(ctx) do
    {:ok, bot} = Runner.fetch_live_bot(ctx.bot_hash)

    {:ok, :started} =
      Runner.start_by_origin(bot, seal(ctx.bot_identity, auth_token()), pop(ctx.origin_identity))
  end

  defp pop(identity) do
    challenge = :crypto.strong_rand_bytes(32)
    %{challenge: challenge, signature: EnigmaPq.sign(challenge, identity.sign_skey)}
  end

  # Like a server restart: the Worker is gone, its kept keys are not
  # (`Runner.stop/1` would drop them)
  defp crash!(ctx) do
    stop_bot!(ctx.bot_hash)
    :ok = wait_until(fn -> not Worker.running?(ctx.bot_hash) end, "bot stopped", interval: 10)
  end

  defp assert_stopped(ctx) do
    :ok = wait_until(fn -> not Worker.running?(ctx.bot_hash) end, "bot stopped", interval: 10)
    assert kept(ctx) == nil
  end

  defp kept(ctx), do: AdminDb.get({:review_bot, ctx.bot_hash})

  defp signed_tombstone(ctx) do
    OriginBot
    |> struct(%{ctx.signed_bot | deleted_flag: true})
    |> Map.put(:owner_timestamp, ctx.signed_bot.owner_timestamp + 1)
    |> sign_with_hash(ctx.origin_identity.sign_skey, &OriginBotSignHash.from_binary/1)
  end

  defp tombstone(ctx) do
    signed = signed_tombstone(ctx)

    %{
      "type" => "update",
      "original" => %{"bot_hash" => ctx.bot_hash},
      "changes" => %{
        "deleted_flag" => true,
        "owner_timestamp" => signed.owner_timestamp,
        "sign_b64" => signed.sign_b64,
        "sign_hash" => signed.sign_hash
      },
      "syncMetadata" => %{"relation" => "origin_bots"}
    }
  end
end
