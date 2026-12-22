defmodule Chat.ReviewBot.RunnerReconcileTest do
  @moduledoc "`Runner.reconcile/0` fails one broken kept bot alone; the others still start."
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReviewBotFixtures,
    only: [auth_token: 0, seal: 2, setup_origin_with_bot: 0, start_bot_registry!: 0]

  alias Chat.AdminDb
  alias Chat.Pq.ServerIdentity
  alias Chat.ReviewBot.Identity
  alias Chat.ReviewBot.Runner
  alias Chat.ReviewBot.Worker

  @malformed_hash "not-a-hash"

  setup do
    :ets.delete_all_objects(:buckitup_deferred_records)
    start_bot_registry!()
    ctx = setup_origin_with_bot()
    on_exit(fn -> Enum.each([ctx.bot_hash, @malformed_hash], &Runner.forget/1) end)
    ctx
  end

  test "a kept bot whose restore raises fails alone, the others start", ctx do
    keep_without_running(ctx.bot_hash, seal(ctx.bot_identity, auth_token()))
    keep_without_running(@malformed_hash, seal(ctx.bot_identity, auth_token()))

    assert %{failed: 1, started: 1} = Runner.reconcile()
    assert Worker.running?(ctx.bot_hash)
  end

  test "a kept bot whose sealed keys do not open fails and keeps its keys", ctx do
    foreign = EnigmaPq.generate_identity()
    sealed = Identity.seal_for_server(ctx.bot_identity, auth_token(), foreign.crypt_pkey)
    keep_without_running(ctx.bot_hash, sealed)

    assert %{failed: 1} = Runner.reconcile()
    refute Worker.running?(ctx.bot_hash)
    assert %{sealed: ^sealed} = AdminDb.get({:review_bot, ctx.bot_hash})
  end

  test "a running kept bot is counted as running, not started again", ctx do
    {:ok, bot} = Runner.fetch_live_bot(ctx.bot_hash)
    {:ok, :started} = Runner.start_by_origin(bot, seal(ctx.bot_identity, auth_token()), pop(ctx))
    pid = Worker.whereis(ctx.bot_hash)

    assert %{running: 1} = Runner.reconcile()
    assert Worker.whereis(ctx.bot_hash) == pid
  end

  test "a malformed sign_skey is an identity mismatch, not a crash", ctx do
    {:ok, bot} = Runner.fetch_live_bot(ctx.bot_hash)
    broken = %{ctx.bot_identity | sign_skey: "not a key"}
    sealed = Identity.seal_for_server(broken, auth_token(), ServerIdentity.get().crypt_pkey)

    assert {:error, :identity_mismatch} = Runner.start_by_origin(bot, sealed, pop(ctx))
    refute Worker.running?(ctx.bot_hash)
  end

  test "stop of a bot that is not running forgets it and says so", ctx do
    keep_without_running(ctx.bot_hash, seal(ctx.bot_identity, auth_token()))

    assert {:error, :not_running} = Runner.stop(ctx.bot_hash)
    assert AdminDb.get({:review_bot, ctx.bot_hash}) == nil
  end

  # Like a reboot: kept keys, no Worker
  defp keep_without_running(bot_hash, sealed),
    do: AdminDb.put({:review_bot, bot_hash}, %{bot_hash: bot_hash, sealed: sealed})

  defp pop(ctx) do
    challenge = :crypto.strong_rand_bytes(32)
    %{challenge: challenge, signature: EnigmaPq.sign(challenge, ctx.origin_identity.sign_skey)}
  end
end
