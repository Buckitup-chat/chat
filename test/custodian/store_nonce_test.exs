defmodule Custodian.StoreNonceTest do
  # Moves the global TimeKeeper offset
  use ChatWeb.DataCase, async: false

  alias Chat.TimeKeeper
  alias Custodian.Store
  alias Custodian.Store.Nonce

  @window 300

  setup do
    saved = TimeKeeper.monotonic_offset()
    on_exit(fn -> set_offset(saved) end)
  end

  test "a nonce is spent once, and the row is what remembers it" do
    ts = TimeKeeper.now_unix()

    assert :ok = Store.claim_nonce("n1", ts)
    assert {:error, :used} = Store.claim_nonce("n1", ts)
    assert [%Nonce{nonce: "n1", ts: ^ts}] = Repo.all(Nonce)
  end

  test "a ts outside the window is refused and its nonce not kept" do
    now = TimeKeeper.now_unix()

    assert {:error, :stale} = Store.claim_nonce("old", now - @window - 1)
    assert {:error, :future} = Store.claim_nonce("early", now + 60)
    assert [] == Repo.all(Nonce)
  end

  test "nonces are swept once their ts leaves the window" do
    now = TimeKeeper.now_unix()
    :ok = Store.claim_nonce("first", now)

    set_time(now + @window + 5)

    assert :ok = Store.claim_nonce("second", now + @window)
    assert [%Nonce{nonce: "second"}] = Repo.all(Nonce)
    assert {:error, :stale} = Store.claim_nonce("first", now)
  end

  test "a ts up to 30 s ahead of the node is in the window" do
    now = TimeKeeper.now_unix()

    assert :ok = Store.claim_nonce("ahead", now + 30)
    assert {:error, :future} = Store.claim_nonce("too-far", now + 31)
  end

  test "a swept nonce stays refused after the clock goes back" do
    now = TimeKeeper.now_unix()
    :ok = Store.claim_nonce("first", now)

    set_time(now + @window + 5)
    :ok = Store.claim_nonce("second", now + @window)

    set_time(now)

    assert [%Nonce{nonce: "second"}] = Repo.all(Nonce)
    assert {:error, :stale} = Store.claim_nonce("first", now)
  end

  test "a given back nonce can be spent again" do
    ts = TimeKeeper.now_unix()
    :ok = Store.claim_nonce("n1", ts)

    assert :ok = Store.release_nonce("n1", ts)
    assert [] == Repo.all(Nonce)
    assert :ok = Store.claim_nonce("n1", ts)
  end

  test "giving back a swept or an unknown nonce changes nothing" do
    now = TimeKeeper.now_unix()
    :ok = Store.claim_nonce("first", now)
    set_time(now + @window + 5)
    :ok = Store.claim_nonce("second", now + @window)

    assert :ok = Store.release_nonce("first", now)
    assert :ok = Store.release_nonce("never", now)
    assert [%Nonce{nonce: "second"}] = Repo.all(Nonce)
    assert {:error, :stale} = Store.claim_nonce("first", now)
  end

  for {name, drift} <- [{"behind", -86_400}, {"ahead of", 86_400}] do
    @drift drift
    test "with TimeKeeper #{name} the system clock a nonce in the window is not swept" do
      now = System.os_time(:second) + @drift
      set_time(now)

      assert :ok = Store.claim_nonce("first", now - @window + 10)
      assert :ok = Store.claim_nonce("second", now)
      assert {:error, :used} = Store.claim_nonce("first", now - @window + 10)
    end
  end

  defp set_time(unix), do: unix |> TimeKeeper.monotonic_offset() |> set_offset()
  defp set_offset(offset), do: :persistent_term.put({TimeKeeper, :offset}, offset)
end
