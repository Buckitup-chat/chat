defmodule ChatWeb.Recovery.AlertsControllerTest do
  @moduledoc "Not async: the recovery config is one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryAlertFixtures
  import Chat.Test.RecoveryReadApiFixtures, only: [configure_chain: 0]
  import Custodian.Test.ReleaseFixtures, only: [wallet: 0, personal_sign: 2]

  alias Chat.Recovery.Indexer.CaughtUp
  alias Chat.Recovery.Indexer.IndexedEvent
  alias Chat.Recovery.OwnerProof
  alias Chat.Repo
  alias Chat.TimeKeeper

  setup do
    configure_chain()
    owner = wallet()
    now = TimeKeeper.now_unix()

    owners_events =
      [
        [{1, :voting}],
        [{1, {:quorum, now + 3600, now + 7200}}],
        [{1, {:quorum, now - 3600, now + 3600}}],
        [{1, {:quorum, now - 7200, now - 3600}}],
        [{1, :cancelled}]
      ]
      |> Enum.flat_map(&secret_events(owner.address, secret_id(), &1))

    events = owners_events ++ secret_events(wallet().address, secret_id(), [{1, :voting}])

    %{owner: owner, events: events}
  end

  test "only live rounds on the owner's secrets alert", %{
    conn: conn,
    owner: owner,
    events: events
  } do
    index(events)

    alerts = conn |> alerts(owner) |> json_response(200)

    # Voting, time lock and window; the window still alerts, the owner can cancel
    assert ~w(QUORUM_REACHED QUORUM_REACHED RECOVERY_STARTED RECOVERY_STARTED RECOVERY_STARTED) ==
             alerts |> Enum.map(& &1["type"]) |> Enum.sort()

    assert Enum.all?(alerts, &(&1["round"] == 1 and &1["chainId"] == 10))
    assert alerts |> Enum.map(& &1["eventId"]) |> Enum.uniq() |> length() == 5
  end

  test "an id added again under another owner alerts only that owner", %{conn: conn} do
    [owner, other] = [wallet(), wallet()]
    id = secret_id()

    owners = secret_events(owner.address, id, [])
    others = other.address |> secret_events(id, [{1, :voting}]) |> after_blocks(owners)
    index(owners ++ others)

    assert [] == conn |> alerts(owner) |> json_response(200)
    assert [%{"type" => "RECOVERY_STARTED"}] = conn |> alerts(other) |> json_response(200)
  end

  test "two servers indexing the contract answer the same, with no subscription on either",
       %{conn: conn, owner: owner, events: events} do
    index(events)
    one_pass = conn |> alerts(owner) |> json_response(200)

    # Another server: the same blocks, read in two passes, the later one first
    Repo.delete_all(IndexedEvent)
    index(events, 501..1_000)
    index(events, 1..500)

    assert one_pass == conn |> alerts(owner) |> json_response(200)
    assert [_ | _] = one_pass
  end

  test "a closed round yields no alert", %{conn: conn, owner: owner} do
    now = TimeKeeper.now_unix()

    [
      [{1, :cancelled}],
      [{1, {:quorum, now - 20, now - 10}}],
      [{1, :voting}, :revoked]
    ]
    |> Enum.flat_map(&secret_events(owner.address, secret_id(), &1))
    |> index()

    assert [] == conn |> alerts(owner) |> json_response(200)
  end

  describe "the owner's proof is required:" do
    setup %{events: events} do
      index(events)
    end

    test "a stale or future ts", %{conn: conn, owner: owner} do
      now = TimeKeeper.now_unix()

      assert %{"message" => "stale proof" <> _} =
               conn |> alerts(owner, ts: now - 301) |> json_response(401)

      assert %{"message" => "ts is in the future"} =
               conn |> alerts(owner, ts: now + 60) |> json_response(401)
    end

    test "a ts a few seconds ahead passes: a device may have no RTC", %{conn: conn, owner: owner} do
      assert [_ | _] = conn |> alerts(owner, ts: TimeKeeper.now_unix() + 5) |> json_response(200)
    end

    test "another wallet's signature, or none that parses", %{conn: conn, owner: owner} do
      assert %{"message" => "signature does not match the wallet"} =
               conn |> alerts(owner, signer: wallet()) |> json_response(401)

      assert %{"message" => "bad signature"} =
               conn |> alerts(owner, sig: "0x1234") |> json_response(401)
    end

    test "a signature over another ts", %{conn: conn, owner: owner} do
      now = TimeKeeper.now_unix()
      sig = owner.address |> OwnerProof.read_message(now - 1) |> personal_sign(owner.key)

      assert conn |> alerts(owner, ts: now, sig: sig) |> json_response(401)
    end

    test "missing or malformed fields", %{conn: conn, owner: owner} do
      ts = TimeKeeper.now_unix()

      assert conn |> get("/recovery/api/alerts?ts=#{ts}&sig=0x00") |> json_response(400)

      assert conn
             |> get("/recovery/api/alerts?wallet=nope&ts=#{ts}&sig=0x00")
             |> json_response(400)

      assert conn
             |> get("/recovery/api/alerts?wallet=#{owner.address}&ts=#{ts}")
             |> json_response(400)

      assert %{"message" => "ts must be unix seconds"} =
               conn
               |> get("/recovery/api/alerts?wallet=#{owner.address}&ts=soon&sig=0x00")
               |> json_response(401)
    end
  end

  test "nothing indexed answers 503, not an empty list", %{conn: conn, owner: owner} do
    assert conn |> alerts(owner) |> json_response(503)
  end

  test "an index behind the chain answers 503, not a round that may be over",
       %{conn: conn, owner: owner, events: events} do
    index(events)
    CaughtUp.forget()

    assert %{"message" => "The index is catching up"} =
             conn |> alerts(owner) |> json_response(503)
  end

  defp alerts(conn, owner, opts \\ []) do
    ts = Keyword.get(opts, :ts, TimeKeeper.now_unix())
    signer = Keyword.get(opts, :signer, owner)

    sig =
      Keyword.get_lazy(opts, :sig, fn ->
        owner.address |> OwnerProof.read_message(ts) |> personal_sign(signer.key)
      end)

    get(conn, "/recovery/api/alerts", %{wallet: String.upcase(owner.address), ts: ts, sig: sig})
  end

  # The same events, mined in the blocks after `earlier`'s
  defp after_blocks(events, earlier) do
    last = earlier |> Enum.map(& &1.block_number) |> Enum.max()

    events
    |> Enum.with_index(1)
    |> Enum.map(fn {event, index} ->
      %{
        event
        | block_number: last + index,
          tx_hash: "0x" <> Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)
      }
    end)
  end
end
