defmodule Chat.Recovery.Notifications.BuckitupTest do
  @moduledoc "Not async: the recovery config, the gate and the owner are one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReadGateHelpers, only: [identity_with_card: 1, put_gate: 2]
  import Chat.Test.RecoveryAlertFixtures
  import Chat.Test.RecoveryNotificationFixtures
  import Chat.Test.RecoveryReadApiFixtures, only: [configure_chain: 1]
  import Chat.Test.RecoveryWitnessFixtures, only: [revoke_witness: 1, vouch_for_witness: 1]
  import Custodian.Test.ReleaseFixtures, only: [wallet: 0]

  alias Chat.Challenge
  alias Chat.Data.Integrity
  alias Chat.Data.Schemas.DialogKey
  alias Chat.Data.Schemas.DialogMessage
  alias Chat.Data.Types.DialogHash
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Recovery.Notifications.Buckitup
  alias Chat.Recovery.Notifications.Delivery
  alias Chat.Recovery.Notifications.Delivery.SentLog
  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Repo
  alias Chat.TimeKeeper

  @path "/recovery/api/notifications/subscriptions"

  setup do
    configure_chain(%{telegram_token: nil})
    {identity, card} = identity_with_card("Alice")
    account = Map.put(identity, :user_hash, card.user_hash)
    put_gate(:open, card)

    %{wallet: wallet(), account: account, now: TimeKeeper.now_unix()}
  end

  describe "enrolment" do
    test "takes the wallet's signature and the account's proof", ctx do
      assert %{"id" => id, "kind" => "buckitup"} =
               created = ctx |> enrol() |> json_response(201)

      refute Map.has_key?(created, "secret")
      assert [%Subscription{id: ^id} = sub] = Repo.all(Subscription)
      assert sub.wallet == String.downcase(ctx.wallet.address)
      assert sub.target == ctx.account.user_hash
    end

    test "is refused without either half", ctx do
      {stranger, _card} = identity_with_card("Stranger")

      assert ctx |> enrol(%{"auth" => nil}) |> json_response(401)
      assert ctx |> enrol(%{"auth" => account_proof(stranger)}) |> json_response(401)
      assert ctx |> enrol(%{"auth" => %{"challenge_id" => "x"}}) |> json_response(401)
      assert ctx |> enrol(%{"sig" => nil}) |> json_response(400)

      foreign = proof(ctx.wallet, {:subscribe, "buckitup", "u_other"})["sig"]
      assert ctx |> enrol(%{"sig" => foreign}) |> json_response(401)

      assert [] == Repo.all(Subscription)
    end

    test "is refused for an account this server does not know", ctx do
      unknown = "u_" <> String.duplicate("0", 128)
      ctx = put_in(ctx.account.user_hash, unknown)

      assert %{"message" => "account not proven: unknown_user"} =
               ctx |> enrol() |> json_response(401)
    end

    for mode <- [:guarded, :trust] do
      test "in #{mode} is refused while the bot cannot write", ctx do
        put_gate(unquote(mode), ctx.account)

        assert %{"reason" => "witness_not_vouched"} = ctx |> enrol() |> json_response(403)
        assert [] == Repo.all(Subscription)

        vouch_for_witness(ctx.account)
        assert ctx |> enrol() |> json_response(201)
      end
    end
  end

  describe "delivery" do
    for mode <- [:open, :guarded, :trust] do
      test "in #{mode} one live event is one dialog message from the bot", ctx do
        put_gate(unquote(mode), ctx.account)
        vouch_for_witness(ctx.account)
        ctx |> enrol() |> json_response(201)
        id = secret_id()
        ctx.wallet.address |> secret_events(id, [{1, :voting}]) |> index()

        assert 1 == Delivery.pass(Buckitup, ctx.now)
        assert 0 == Delivery.pass(Buckitup, ctx.now + 10)

        assert [message] = Repo.all(DialogMessage)
        assert message.sender_hash == KeyWitnessBot.user_hash()

        assert message.dialog_hash ==
                 DialogHash.for_pair(KeyWitnessBot.user_hash(), ctx.account.user_hash)

        assert EnigmaPq.verify(
                 Integrity.signature_payload(message),
                 message.sign_b64,
                 KeyWitnessBot.sign_pkey()
               )

        assert [text] = read_messages(ctx.account)
        assert text =~ "secret: #{id}"
      end
    end

    test "the text is the round's, with its times once they are set", ctx do
      ctx |> enrol() |> json_response(201)
      id = secret_id()
      execute_after = ctx.now + 3600
      rounds = [{1, {:quorum, execute_after, ctx.now + 7200}}]
      ctx.wallet.address |> secret_events(id, rounds) |> index()

      assert 2 == Delivery.pass(Buckitup, ctx.now)
      assert [%DialogKey{}] = Repo.all(DialogKey)

      texts = read_messages(ctx.account)
      quorum = Enum.find(texts, &(&1 =~ "type: QUORUM_REACHED"))
      started = Enum.find(texts, &(&1 =~ "type: RECOVERY_STARTED"))

      assert quorum =~ "round: 1\n"
      assert quorum =~ "executeAfter: #{execute_after} ("
      assert quorum =~ "expiresAt: #{ctx.now + 7200} ("
      assert quorum =~ ~r/event: \S+/

      assert String.ends_with?(
               quorum,
               "\n\nIf this is not you, veto before executeAfter. " <>
                 "Until expiresAt a veto still ends the access."
             )

      assert String.ends_with?(started, "\n\nIf this is not you, veto now.")
      refute started =~ "executeAfter"
      refute started =~ "expiresAt"
    end

    test "a retry of an alert stored but not marked sent adds no second message", ctx do
      ctx |> enrol() |> json_response(201)
      ctx.wallet.address |> secret_events(secret_id(), [{1, :voting}]) |> index()
      assert 1 == Delivery.pass(Buckitup, ctx.now)
      assert [message] = Repo.all(DialogMessage)

      # The power went before `SentLog.mark_sent/2`: the lease runs out unsent
      Repo.update_all(SentLog, set: [sent_at: nil])

      assert 1 == Delivery.pass(Buckitup, ctx.now + 61)
      assert [message] == Repo.all(DialogMessage)
      assert 0 == Delivery.pass(Buckitup, ctx.now + 122)
    end

    test "waits, attempts unspent, while the gate refuses the bot", ctx do
      put_gate(:guarded, ctx.account)
      vouch_for_witness(ctx.account)
      ctx |> enrol() |> json_response(201)
      ctx.wallet.address |> secret_events(secret_id(), [{1, :voting}]) |> index()

      revoke_witness(ctx.account)
      assert 0 == Delivery.pass(Buckitup, ctx.now)
      assert [] == Repo.all(SentLog)

      vouch_for_witness(ctx.account)
      assert 1 == Delivery.pass(Buckitup, ctx.now + 600)
    end
  end

  # Helpers

  defp enrol(ctx, changes \\ %{}) do
    target = ctx.account.user_hash

    body =
      ctx.wallet
      |> proof({:subscribe, "buckitup", target})
      |> Map.merge(%{
        "kind" => "buckitup",
        "target" => target,
        "auth" => account_proof(ctx.account)
      })
      |> Map.merge(changes)

    post(ctx.conn, @path, body)
  end

  defp account_proof(identity) do
    {challenge_id, challenge} = Challenge.store()
    signature = challenge |> EnigmaPq.sign(identity.sign_skey) |> Base.encode64(padding: false)

    %{"challenge_id" => challenge_id, "signature" => signature}
  end

  # As the owner's client reads them: the bot's key unwrapped from its dialog key
  defp read_messages(account) do
    [key] = Repo.all(DialogKey)
    secret = EnigmaPq.decapsulate_secret(key.peer_kem_wrap_key_b64, account.crypt_skey)
    wrap_key = EnigmaPq.hkdf_derive(secret, "buckitup/dialog-wrap/v1", "wrap")
    message_key = EnigmaPq.aes_gcm_decrypt(key.peer_wrapped_msg_key_b64, wrap_key)

    for message <- Repo.all(DialogMessage),
        do: message.content_b64 |> EnigmaPq.aes_gcm_decrypt(message_key) |> Jason.decode!()
  end
end
