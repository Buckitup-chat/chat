defmodule Chat.Data.VouchToken.UnitCopyRetryTest do
  @moduledoc """
  A revoke on its way from internal (`unit_b`) to a drive (`unit_a`) when queries time
  out: the drive gets it on a later attempt, or does not become the Default.

  Not async: the Default unit is one per VM.
  """

  use Chat.Test.PgPairCase, mode: :committed, async: false

  import Chat.Storage.Link, only: [~>: 2]
  import Chat.Test.DefaultUnitFixtures
  import Chat.Test.VouchChainFixtures

  alias Chat.Data.Schemas.UserCard
  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.VouchToken, as: VouchTokenData
  alias Chat.Storage.Link
  alias Chat.Storage.Link.Filter
  alias Chat.Storage.Pg.BatchSync.TableSync
  alias Chat.Storage.PlanRunner
  alias Chat.Test.PgPairHelper.Db

  @moduletag :capture_log

  @scope "device.BK-001.storage.write"

  # Internal, whose first read times out
  defmodule SlowOnce do
    def all(query) do
      case Process.put(:timed_out?, true) do
        nil -> raise %Postgrex.Error{postgres: %{code: :query_canceled, message: "timeout"}}
        true -> UnitBRepo.all(query)
      end
    end
  end

  setup :beside_internal

  # The drive holds the grant, internal the newer revoke
  setup %{unit_a: a, unit_b: b} do
    switch_default(a)
    {:ok, parties} = vouch_parties(%{})
    parties = Map.new(parties)
    vouch(parties, :owner, :alice, @scope, ts: 1)
    :ok = Link.bootstrap(a ~> b)

    switch_default(b)
    vouch(parties, :owner, :alice, @scope, ts: 2, deleted_flag: true)

    filter = %Filter{schemas: [UserCard, VouchToken], cub_scope: fn _link -> [] end}
    {:ok, vouches: Link.new(b, a, filter: filter)}
  end

  test "a read that times out once does not hold back the revoke" do
    config =
      Map.merge(VouchTokenData.batch_sync_config(), %{
        id_field: [:kind, :issuer_hash, :subject_hash],
        conflict_target: [:kind, :issuer_hash, :subject_hash]
      })

    assert {:ok, 1} = TableSync.sync_table(SlowOnce, UnitARepo, VouchToken, 500, config)
    assert revoked_on_drive?()
  end

  test "a write that times out once does not hold back the revoke", ctx do
    time_out_writes(1)

    assert :ok = Link.bootstrap(ctx.vouches)
    assert revoked_on_drive?()
  end

  test "a write that keeps timing out halts the plan before the switch", ctx do
    time_out_writes(3)
    test = self()

    runner =
      start_supervised!(
        {PlanRunner,
         plan: [{:bootstrap, ctx.vouches}, {:switch_default, ctx.unit_a}],
         switch_default: &send(test, {:switched, &1})}
      )

    assert {:halted, {:bootstrap, _link}, {:aborted, %{aborted_at: VouchToken}}} =
             await_end(runner)

    refute_received {:switched, _unit}
    refute revoked_on_drive?()
  end

  defp revoked_on_drive? do
    [%{deleted_flag: deleted?}] = UnitARepo.all(VouchToken)
    deleted?
  end

  # The drive's Postgres cancels the next `count` writes of vouches. A sequence counts
  # them, as a rollback does not take its value back.
  defp time_out_writes(count) do
    on_exit(fn ->
      Db.with_conn(UnitARepo.config(), UnitARepo.config()[:database], fn conn ->
        Db.query!(conn, "DROP FUNCTION time_out_write() CASCADE")
        Db.query!(conn, "DROP SEQUENCE timed_out_writes")
      end)
    end)

    Db.query!(UnitARepo, "CREATE SEQUENCE timed_out_writes")

    Db.query!(UnitARepo, """
    CREATE FUNCTION time_out_write() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF nextval('timed_out_writes') <= #{count} THEN
        RAISE EXCEPTION 'timeout' USING ERRCODE = 'query_canceled';
      END IF;
      RETURN NEW;
    END $$
    """)

    Db.query!(UnitARepo, """
    CREATE TRIGGER time_out_write BEFORE INSERT ON vouch_tokens
    FOR EACH ROW EXECUTE FUNCTION time_out_write()
    """)
  end

  defp await_end(runner, attempts \\ 250) do
    case PlanRunner.info(runner) do
      %{status: :running} when attempts > 0 ->
        Process.sleep(20)
        await_end(runner, attempts - 1)

      %{status: status} ->
        status
    end
  end
end
