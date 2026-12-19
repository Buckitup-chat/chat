defmodule Chat.ReviewBot.RunnerTest do
  @moduledoc "A started bot's keys are kept in AdminDb; `restore/0` starts it again at boot."
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReviewBotFixtures,
    only: [auth_token: 0, setup_origin_with_bot: 0, start_bot_registry!: 0]

  import Chat.Test.ReviewFixtures, only: [sign_with_hash: 3]
  import ChatWeb.LiveTestHelpers, only: [wait_until: 3]
  import Ecto.Query

  alias Chat.AdminDb
  alias Chat.Data.Schemas.OriginBot
  alias Chat.Data.Types.OriginBotSignHash
  alias Chat.NetworkSynchronization.Electric.ShapeWriter
  alias Chat.Pq.Ingest
  alias Chat.Repo
  alias Chat.ReviewBot.Runner
  alias Chat.ReviewBot.Worker

  setup do
    :ets.delete_all_objects(:buckitup_deferred_records)
    start_bot_registry!()
    ctx = setup_origin_with_bot()
    on_exit(fn -> Runner.forget(ctx.bot_hash) end)
    ctx
  end

  test "a started bot's keys are kept", ctx do
    {:ok, _pid} = start!(ctx)

    assert %{bot_hash: bot_hash, identity: identity, auth_token: token} = kept(ctx)
    assert bot_hash == ctx.bot_hash
    assert identity.sign_skey == ctx.bot_identity.sign_skey
    assert token == auth_token()
  end

  test "restore starts a kept bot again", ctx do
    {:ok, pid} = start!(ctx)
    crash!(ctx, pid)

    Runner.restore()

    assert Worker.running?(ctx.bot_hash)
    assert :ok = Worker.verify_auth(ctx.bot_hash, auth_token())
  end

  test "restore drops a deleted bot and does not start it", ctx do
    {:ok, pid} = start!(ctx)
    crash!(ctx, pid)

    from(b in OriginBot, where: b.bot_hash == ^ctx.bot_hash)
    |> Repo.update_all(set: [deleted_flag: true])

    Runner.restore()

    refute Worker.running?(ctx.bot_hash)
    assert kept(ctx) == nil
  end

  test "stop forgets the bot", ctx do
    {:ok, _pid} = start!(ctx)

    Runner.stop(ctx.bot_hash)

    assert kept(ctx) == nil
  end

  test "an ingested tombstone of the bot's row forgets it", ctx do
    {:ok, _pid} = start!(ctx)

    assert {:ok, _txid, _changes} =
             Ingest.apply([tombstone(ctx)], Ingest.self_pop(ctx.origin_identity.sign_skey))

    assert Repo.get(OriginBot, ctx.bot_hash).deleted_flag
    assert kept(ctx) == nil
  end

  test "a tombstone from a peer forgets it", ctx do
    {:ok, _pid} = start!(ctx)

    assert {:ok, _} = ShapeWriter.write(:origin_bot, :update, signed_tombstone(ctx))

    assert Repo.get(OriginBot, ctx.bot_hash).deleted_flag
    assert kept(ctx) == nil
  end

  defp start!(ctx) do
    {:ok, bot} = Runner.fetch_live_bot(ctx.bot_hash)
    challenge = :crypto.strong_rand_bytes(32)

    pop = %{
      challenge: challenge,
      signature: EnigmaPq.sign(challenge, ctx.origin_identity.sign_skey)
    }

    {:ok, :started} = Runner.start_by_origin(bot, ctx.bot_identity, auth_token(), pop)
    {:ok, Worker.whereis(ctx.bot_hash)}
  end

  # Like a server restart: the Worker is gone, its kept keys are not
  # (`Runner.stop/1` would drop them)
  defp crash!(ctx, pid) do
    DynamicSupervisor.terminate_child(Chat.ReviewBot.WorkerSupervisor, pid)
    :ok = wait_until(fn -> not Worker.running?(ctx.bot_hash) end, "bot stopped", interval: 10)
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
