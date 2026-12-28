defmodule Chat.Pq.KeyWitnessBotTest do
  @moduledoc "Not async: the gate mode and the device owner are one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReadGateHelpers, only: [identity_with_card: 1, put_gate: 2]
  import Chat.Test.RecoveryWitnessFixtures, only: [vouch_for_witness: 1]
  import Support.RetryHelper, only: [retry_until: 2]
  import Support.Rewire

  alias Chat.Data.Schemas.UserCard
  alias Chat.Data.User
  alias Chat.DeviceId
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Pq.ServerIdentity
  alias Chat.Pq.WriteGate
  alias Chat.Repo

  defmodule UserMock do
    defdelegate upsert_card(changeset), to: User

    def get_card(user_hash) do
      if Application.get_env(:chat, __MODULE__) == :down,
        do: raise("no database"),
        else: User.get_card(user_hash)
    end
  end

  rewire(Chat.Pq.KeyWitnessBot.Card, [{User, UserMock}, as: RetriedCard])

  test "device_identity names the bot, which is not the SyncBot", %{conn: conn} do
    identity = conn |> get("/electric/v1/device_identity") |> json_response(200)

    assert %{"user_hash" => user_hash, "sign_pkey" => sign_pkey} = identity["key_witness_bot"]
    assert user_hash == KeyWitnessBot.user_hash()
    assert Base.decode64!(sign_pkey, padding: false) == KeyWitnessBot.sign_pkey()

    refute user_hash == identity["sync_bot"]["user_hash"]
    refute sign_pkey == identity["sync_bot"]["sign_pkey"]
    assert identity["sync_bot"]["user_hash"] == ServerIdentity.user_hash()
  end

  test "the keypair outlives a restart of the bot" do
    # Stored anew first: another test may have emptied AdminDB
    restart_bot()
    user_hash = KeyWitnessBot.user_hash()

    restart_bot()

    assert user_hash == KeyWitnessBot.user_hash()
  end

  defp restart_bot do
    :ok = Supervisor.terminate_child(Chat.Supervisor, KeyWitnessBot)
    {:ok, _pid} = Supervisor.restart_child(Chat.Supervisor, KeyWitnessBot)
  end

  test "its state shows no secret key" do
    refute KeyWitnessBot |> :sys.get_status() |> inspect(limit: :infinity) =~ "skey"
  end

  test "a bad value fails in the caller, not in the process that holds the keys" do
    bot = Process.whereis(KeyWitnessBot)

    assert_raise FunctionClauseError, fn -> KeyWitnessBot.message_key(nil) end
    assert_raise FunctionClauseError, fn -> KeyWitnessBot.sign(nil) end

    assert bot == Process.whereis(KeyWitnessBot)
  end

  describe "the bot's card" do
    test "is a valid card of its own name, stored once" do
      :ok = KeyWitnessBot.Card.store()
      stored = Repo.get(UserCard, KeyWitnessBot.user_hash())

      assert stored.name == "KeyWitnessBot_#{DeviceId.id()}"
      assert User.valid_card?(stored)

      :ok = KeyWitnessBot.Card.store()
      assert stored == Repo.get(UserCard, KeyWitnessBot.user_hash())
    end

    test "makes the bot no device owner" do
      put_gate(:open, nil)

      :ok = KeyWitnessBot.Card.store()

      assert nil == OwnerBootstrap.owner()
    end

    test "is stored once the migrations have run" do
      start_supervised!(KeyWitnessBot.Card)
      :sys.get_state(KeyWitnessBot.Card)
      Repo.delete_all(UserCard)

      Phoenix.PubSub.broadcast(Chat.PubSub, "storage", {:store_migrated, :internal})
      :sys.get_state(KeyWitnessBot.Card)

      assert %UserCard{} = Repo.get(UserCard, KeyWitnessBot.user_hash())
    end

    @tag :capture_log
    test "is stored by a retry after a failed write" do
      Application.put_env(:chat, UserMock, :down)
      on_exit(fn -> Application.delete_env(:chat, UserMock) end)

      start_supervised!({RetriedCard, retry_after: 10})
      assert %{retry: retry} = :sys.get_state(RetriedCard)
      assert is_reference(retry)
      assert nil == Repo.get(UserCard, KeyWitnessBot.user_hash())

      Application.delete_env(:chat, UserMock)

      retry_until(1_000, fn ->
        assert %UserCard{} = Repo.get(UserCard, KeyWitnessBot.user_hash())
      end)
    end
  end

  for mode <- [:guarded, :trust] do
    test "in #{mode} the owner's vouches let the bot write dialogs, and nothing else" do
      {owner, card} = identity_with_card("Owner")
      put_gate(unquote(mode), card)
      refute KeyWitnessBot.can_write?()

      owner |> Map.put(:user_hash, card.user_hash) |> vouch_for_witness()

      assert KeyWitnessBot.can_write?()

      for shape <- [:user_storage, :file, :review, :dialog_message_reactions],
          do: assert({:error, _} = WriteGate.check_access(KeyWitnessBot.user_hash(), shape))
    end
  end
end
