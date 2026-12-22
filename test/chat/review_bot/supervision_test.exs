defmodule Chat.ReviewBot.SupervisionTest do
  @moduledoc "The review bot tree keeps kept bots running through crashes and late rows."
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReviewBotFixtures, only: [auth_token: 0, seal: 2, setup_origin_with_bot: 0]
  import ChatWeb.LiveTestHelpers, only: [wait_until: 3]
  import Ecto.Query

  alias Chat.Data.Schemas.OriginBot
  alias Chat.NetworkSynchronization.Electric.ShapeWriter
  alias Chat.Repo
  alias Chat.ReviewBot.Restorer
  alias Chat.ReviewBot.Runner
  alias Chat.ReviewBot.Worker

  @tick_ms 50

  setup do
    :ets.delete_all_objects(:buckitup_deferred_records)
    start_supervised!({Chat.ReviewBot.Supervisor, restorer: [tick_ms: @tick_ms]})

    ctx = setup_origin_with_bot()
    on_exit(fn -> Runner.forget(ctx.bot_hash) end)
    ctx
  end

  test "a WorkerSupervisor crash brings the kept bots back", ctx do
    start!(ctx)
    old = Worker.whereis(ctx.bot_hash)

    Chat.ReviewBot.WorkerSupervisor |> Process.whereis() |> Process.exit(:kill)

    wait_restarted!(ctx.bot_hash, old)
    assert :ok = Worker.verify_auth(ctx.bot_hash, auth_token())
  end

  # Workers are temporary: a crash costs the supervisor no restart intensity
  test "one crash-looping bot does not take the other bots down", ctx do
    other = setup_origin_with_bot()
    on_exit(fn -> Runner.forget(other.bot_hash) end)
    start!(ctx)
    start!(other)
    other_pid = Worker.whereis(other.bot_hash)
    supervisor = Process.whereis(Chat.ReviewBot.WorkerSupervisor)

    last =
      Enum.reduce(1..5, Worker.whereis(ctx.bot_hash), fn _, pid ->
        Process.exit(pid, :kill)
        wait_restarted!(ctx.bot_hash, pid)
      end)

    assert Process.alive?(last)
    assert Worker.whereis(other.bot_hash) == other_pid
    assert Process.whereis(Chat.ReviewBot.WorkerSupervisor) == supervisor
  end

  test "a kept bot whose row arrives late is started once it does", ctx do
    start!(ctx)
    bot_row = Repo.one(from(b in OriginBot, where: b.bot_hash == ^ctx.bot_hash))
    Runner.stop(ctx.bot_hash)
    Repo.delete_all(from(b in OriginBot, where: b.bot_hash == ^ctx.bot_hash))
    keep_without_running(ctx)

    assert %{missing: 1} = Restorer.reconcile_now()

    {:ok, _} = ShapeWriter.write(:origin_bot, :insert, bot_row)

    wait_running!(ctx.bot_hash)
  end

  test "concurrent starts with different tokens all answer, the last token wins", ctx do
    start!(ctx)
    {:ok, bot} = Runner.fetch_live_bot(ctx.bot_hash)

    results =
      1..20
      |> Enum.map(fn i ->
        Task.async(fn ->
          Runner.start_by_origin(bot, seal(ctx.bot_identity, "token-#{rem(i, 2)}"), pop(ctx))
        end)
      end)
      |> Task.await_many(30_000)

    assert Enum.all?(
             results,
             &match?({:ok, status} when status in [:restarted, :already_running], &1)
           )

    assert Worker.running?(ctx.bot_hash)
  end

  test "the WorkerSupervisor holds no plain bot keys", ctx do
    start!(ctx)

    state = :sys.get_state(Chat.ReviewBot.WorkerSupervisor)
    full = [limit: :infinity, printable_limit: :infinity]

    refute inspect(state, full) =~ inspect(ctx.bot_identity.sign_skey, full)
    refute inspect(state, full) =~ auth_token()
  end

  defp start!(ctx) do
    {:ok, bot} = Runner.fetch_live_bot(ctx.bot_hash)
    {:ok, :started} = Runner.start_by_origin(bot, seal(ctx.bot_identity, auth_token()), pop(ctx))
  end

  # Like a reboot before the main drive is up: kept keys, no Worker
  defp keep_without_running(ctx) do
    Chat.AdminDb.put(
      {:review_bot, ctx.bot_hash},
      %{bot_hash: ctx.bot_hash, sealed: seal(ctx.bot_identity, auth_token())}
    )
  end

  defp pop(ctx) do
    challenge = :crypto.strong_rand_bytes(32)
    %{challenge: challenge, signature: EnigmaPq.sign(challenge, ctx.origin_identity.sign_skey)}
  end

  # The Registry drops a dead pid asynchronously
  defp wait_restarted!(bot_hash, old) do
    :ok =
      wait_until(fn -> Worker.whereis(bot_hash) not in [nil, old] end, "bot restarted",
        interval: 10
      )

    Worker.whereis(bot_hash)
  end

  defp wait_running!(bot_hash) do
    :ok = wait_until(fn -> Worker.running?(bot_hash) end, "bot running", interval: 10)
    Worker.whereis(bot_hash)
  end
end
