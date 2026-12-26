defmodule Chat.Recovery.Gateway.GatingTest do
  @moduledoc "Not async: the device owner and the registries are one per VM."

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryGatewayFixtures
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0, create_owner: 0]
  import Chat.Test.ReviewFixtures, only: [insert_user_card: 1]
  import Chat.Test.VouchChainFixtures, only: [vouch: 5]
  import ExUnit.CaptureLog, only: [capture_log: 1]
  import Support.RetryHelper, only: [retry_until: 2]

  alias Chat.AdminDb
  alias Chat.Data.VouchToken
  alias Chat.Recovery.Gateway.Gating
  alias Chat.Recovery.Gateway.Registration
  alias Chat.Recovery.Gateway.Tunnel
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
      start_supervised!({Gating, debounce: 10, retry_after: 20})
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

    test "a database error keeps the tunnels, and the re-check is retried", ctx do
      socket = open_tunnel(ctx.operator.user_hash)
      gating = Process.whereis(Gating)
      vouch(ctx.parties, :owner, :operator, Gating.scope(), ts: 2, deleted_flag: true)
      Repo.query!("ALTER TABLE vouch_tokens RENAME TO vouch_tokens_away")

      assert capture_log(fn -> Gating.recheck() end) =~ "re-check failed"
      refute_receive {^socket, {:refuse, _}}, 50
      assert Process.whereis(Gating) == gating

      Repo.query!("ALTER TABLE vouch_tokens_away RENAME TO vouch_tokens")
      assert_receive {^socket, {:refuse, :not_vouched}}, 1_000
    end

    test "a revocation made while it was down closes the tunnel once it starts", ctx do
      socket = open_tunnel(ctx.operator.user_hash)
      stop_supervised!(Gating)
      vouch(ctx.parties, :owner, :operator, Gating.scope(), ts: 2, deleted_flag: true)

      start_supervised!(Gating)
      assert_receive {^socket, {:refuse, :not_vouched}}, 1_000
    end

    test "a change nobody notified is found by the periodic re-check", ctx do
      stop_supervised!(Gating)
      start_supervised!({Gating, recheck_every: 20})
      socket = open_tunnel(ctx.operator.user_hash)
      vouch(ctx.parties, :owner, :operator, Gating.scope(), ts: 2, deleted_flag: true)

      assert_receive {^socket, {:refuse, :not_vouched}}, 1_000
    end

    test "a vouch revoked between the check and the claim refuses the registration", ctx do
      :sys.suspend(Tunnels)
      registration = Task.async(fn -> register_socket(ctx) end)
      retry_until(1_000, fn -> assert claim_waits?() end)

      vouch(ctx.parties, :owner, :operator, Gating.scope(), ts: 2, deleted_flag: true)
      :sys.resume(Tunnels)

      assert {:stop, :normal, {1008, "not_vouched"}, _frame, _state} = Task.await(registration)
    end

    defp claim_waits?,
      do:
        Tunnels |> Process.whereis() |> Process.info(:message_queue_len) !=
          {:message_queue_len, 0}

    # The registration of the node's socket, as the server would drive it
    defp register_socket(ctx) do
      {:push, {:text, json}, state} =
        Tunnel.init(%{
          address: {127, 0, 0, 1},
          host: gateway_host(),
          policy: :vouched,
          idle_timeout: 1_000,
          registration_timeout: 1_000
        })

      %{"challenge" => "0x" <> challenge} = Jason.decode!(json)
      proof = tunnel_proof(ctx.key, Base.decode16!(challenge, case: :lower))
      frame = Jason.encode!(%{descriptor: ctx.descriptor, sig: proof})

      Tunnel.handle_in({frame, opcode: :text}, state)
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
