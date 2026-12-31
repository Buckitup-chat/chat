defmodule Chat.Recovery.Node.StoreUnitTest do
  @moduledoc """
  The node's store stays on the internal unit (`Chat.Repo`) when `Default` is
  another one (`unit_a`).

  Not async: the node, its key and the Default unit are one per VM.
  """

  use Chat.Test.PgPairCase, mode: :sandbox, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Ecto.Query, only: [from: 2]

  alias Chat.Recovery.Node
  alias Chat.Repo
  alias Chat.Storage.Unit
  alias Chat.TimeKeeper
  alias Custodian.KeyStore
  alias Custodian.Store
  alias Custodian.Store.Nonce
  alias Custodian.Store.Share
  alias Ecto.Adapters.SQL.Sandbox
  alias Phoenix.PubSub

  @default_key {Chat.Storage.Default, :unit}
  @secret_id "0x" <> String.duplicate("1", 64)
  @owner "0x" <> String.duplicate("a", 40)

  setup :allow_node

  setup do
    :ok = Sandbox.checkout(Repo)
    Sandbox.mode(Repo, {:shared, self()})
    :ok = KeyStore.load_or_create()
    default = :persistent_term.get(@default_key, nil)
    on_exit(fn -> :persistent_term.put(@default_key, default) end)
  end

  test "shares and nonces go to the internal unit and come from it", %{unit_a: unit} do
    switch_default(unit)

    :ok = Store.put(@secret_id, 1, "aa", @owner, {"n0", TimeKeeper.now_unix()})
    :ok = Store.claim_nonce("n1", TimeKeeper.now_unix())

    assert [%Share{version: 1}] = Repo.all(Share)
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
    assert ["n0", "n1"] == from(n in Nonce, select: n.nonce, order_by: n.nonce) |> Repo.all()
    assert [] == UnitARepo.all(Share)
    assert [] == UnitARepo.all(Nonce)
    assert %Share{share_ecies: "aa"} = Store.holding(@secret_id)
  end

  test "the format checked is that of the internal unit", %{unit_a: unit} do
    switch_default(unit)
    assert :ok = Store.check_format()

    set_store_format(3)
    assert {:error, {:store_format, 3}} = Store.check_format()
  end

  test "a share is held after a switch, and after switching back", %{unit_a: unit} do
    :ok = Store.put(@secret_id, 1, "aa", @owner, fresh_nonce())

    switch_default(unit)
    assert %Share{version: 1} = Store.holding(@secret_id)
    :ok = Store.put(@secret_id, 2, "bb", @owner, fresh_nonce())

    switch_default(Unit.internal())
    assert %Share{version: 2} = Store.holding(@secret_id)
  end

  test "a nonce spent before a switch is refused after it", %{unit_a: unit} do
    ts = TimeKeeper.now_unix()
    :ok = Store.claim_nonce("n1", ts)

    switch_default(unit)
    assert {:error, :used} = Store.claim_nonce("n1", ts)
  end

  test "the node serves through a switch, from the same store", %{unit_a: unit} do
    {:ok, checks} = Agent.start_link(fn -> 0 end)

    check_format = fn ->
      Agent.update(checks, &(&1 + 1))
      Store.check_format()
    end

    :ok = Store.put(@secret_id, 1, "aa", @owner, fresh_nonce())
    start_supervised!({Custodian.Supervisor, check_format: check_format})
    await_node()
    assert {:ok, %{secrets: 1} = health} = Node.call(:health)

    switch_default(unit)
    assert {:ok, ^health} = Node.call(:health)
    assert 1 == Agent.get(checks, & &1)
  end

  # Helpers

  # What `Default.switch_to/1` does that the node could notice. The rest of it
  # (Electric, CubDB) has no counterpart on a test unit.
  defp switch_default(unit) do
    :persistent_term.put(@default_key, unit)
    PubSub.broadcast(Chat.PubSub, "storage", {:default_switched, unit})
    await_node()
  end
end
