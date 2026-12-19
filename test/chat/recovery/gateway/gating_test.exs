defmodule Chat.Recovery.Gateway.GatingTest do
  @moduledoc "Not async: the device owner and the registries are one per VM."

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryGatewayFixtures
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0, create_owner: 0]
  import Chat.Test.ReviewFixtures, only: [insert_user_card: 1]
  import Chat.Test.VouchChainFixtures, only: [vouch: 5]

  alias Chat.AdminDb
  alias Chat.Data.VouchToken
  alias Chat.Recovery.Gateway.Gating
  alias Chat.Recovery.Gateway.Registration
  alias Chat.Recovery.Gateway.Tunnels

  @challenge :crypto.strong_rand_bytes(32)

  setup do
    on_exit(fn -> CubDB.delete(AdminDb.db(), :pq_admin) end)

    owner = create_owner()
    operator = create_account()
    insert_user_card(owner)
    key = node_key()

    %{
      key: key,
      operator: operator,
      descriptor: gateway_descriptor(key, operator),
      parties: %{
        hashes: %{owner: owner.user_hash, operator: operator.user_hash},
        identities: %{owner: owner, operator: operator}
      }
    }
  end

  test "the resource forest has the gateway under the device" do
    assert %{"device" => %{device_id: %{"recovery" => %{"gateway" => _}}}} =
             VouchToken.resource_forest()
  end

  describe "registration under `vouched`" do
    test "refuses an operator without a card as unknown_operator", ctx do
      assert {:error, :unknown_operator} = vouched_register(ctx)
    end

    test "refuses a proven operator without a vouch chain as not_vouched", ctx do
      insert_user_card(ctx.operator)
      vouch(ctx.parties, :owner, :operator, "device.other.recovery.gateway", [])

      assert {:error, :not_vouched} = vouched_register(ctx)
    end

    test "registers an operator the owner vouched for", ctx do
      insert_user_card(ctx.operator)
      vouch(ctx.parties, :owner, :operator, Gating.scope(), [])

      assert {:ok, %{proven: true}} = vouched_register(ctx)
    end

    test "registers the gateway's owner's own node", ctx do
      owner = ctx.parties.identities.owner
      descriptor = gateway_descriptor(ctx.key, owner)

      assert {:ok, _node} =
               Registration.register(descriptor, proof(ctx), @challenge, gateway(:vouched))
    end

    test "takes nobody before the gateway has an owner", ctx do
      insert_user_card(ctx.operator)
      vouch(ctx.parties, :owner, :operator, Gating.scope(), [])
      CubDB.delete(AdminDb.db(), :pq_admin)

      assert {:error, :not_vouched} = vouched_register(ctx)
    end

    defp vouched_register(ctx),
      do: Registration.register(ctx.descriptor, proof(ctx), @challenge, gateway(:vouched))

    defp proof(ctx), do: tunnel_proof(ctx.key, @challenge)
  end

  describe "re-checking open tunnels" do
    setup ctx do
      insert_user_card(ctx.operator)
      vouch(ctx.parties, :owner, :operator, Gating.scope(), ts: 1)
      start_supervised!(Tunnels)
      start_supervised!({Gating, debounce: 10})
      :ok
    end

    test "closes the tunnels of an operator whose vouch is revoked", ctx do
      socket = open_tunnel(ctx.operator.user_hash)

      Gating.recheck()
      refute_receive {^socket, {:refuse, _}}, 50

      vouch(ctx.parties, :owner, :operator, Gating.scope(), ts: 2, deleted_flag: true)
      Gating.recheck()
      assert_receive {^socket, {:refuse, :not_vouched}}
    end

    test "re-checks once for changes notified close together", ctx do
      socket = open_tunnel(ctx.operator.user_hash)
      vouch(ctx.parties, :owner, :operator, Gating.scope(), ts: 2, deleted_flag: true)

      for _ <- 1..3, do: send(Gating, {:notification, nil, nil, "vouch_token_changed", ""})

      assert_receive {^socket, {:refuse, :not_vouched}}
      refute_receive {^socket, {:refuse, _}}, 50
    end

    test "the database notifies every vouch token change, synced rows included" do
      assert %{rows: [["A"]]} =
               Repo.query!(
                 "SELECT tgenabled::text FROM pg_trigger WHERE tgname = 'vouch_token_changed_trigger'"
               )
    end

    # A stand-in socket: claims a tunnel and relays what it gets to the test
    defp open_tunnel(operator) do
      test = self()

      socket =
        spawn_link(fn ->
          :ok = Tunnels.claim(node_key().id, {:operator, operator}, {127, 0, 0, 1})
          send(test, :claimed)
          relay(test)
        end)

      receive do
        :claimed -> socket
      after
        1_000 -> raise "the stand-in socket did not claim its tunnel"
      end
    end

    defp relay(test) do
      receive do
        message ->
          send(test, {self(), message})
          relay(test)
      end
    end
  end
end
