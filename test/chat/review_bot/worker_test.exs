defmodule Chat.ReviewBot.WorkerTest do
  use ExUnit.Case, async: true

  alias Chat.Data.User
  alias Chat.Pq.ServerIdentity
  alias Chat.ReviewBot.Identity
  alias Chat.ReviewBot.Worker

  setup do
    bot = User.generate_pq_identity("TestBot")
    bot_card = User.extract_pq_card(bot)
    origin = User.generate_pq_identity("TestOrigin")
    origin_card = User.extract_pq_card(origin)

    start_supervised!({Registry, keys: :unique, name: Chat.ReviewBot.Registry})

    identity = %{sign_skey: bot.sign_skey, crypt_skey: bot.crypt_skey}

    {:ok, bot: bot, bot_card: bot_card, origin_card: origin_card, identity: identity}
  end

  describe "start_link and lifecycle" do
    test "starts and registers via bot_hash", ctx do
      start_worker!(ctx)
      assert Worker.running?(ctx.bot_card.user_hash)
    end

    test "whereis returns pid when running", ctx do
      start_worker!(ctx)
      assert is_pid(Worker.whereis(ctx.bot_card.user_hash))
    end

    test "whereis returns nil when not running", ctx do
      assert Worker.whereis(ctx.bot_card.user_hash) == nil
    end
  end

  describe "info/1" do
    test "returns bot_hash and origin_hash without secrets", ctx do
      start_worker!(ctx)
      info = Worker.info(ctx.bot_card.user_hash)
      assert info.bot_hash == ctx.bot_card.user_hash
      assert info.origin_hash == ctx.origin_card.user_hash
      refute Map.has_key?(info, :identity)
    end
  end

  describe "sign/2" do
    test "signs payload with bot's sign_skey", ctx do
      start_worker!(ctx)
      payload = :crypto.strong_rand_bytes(32)
      signature = Worker.sign(ctx.bot_card.user_hash, payload)
      assert EnigmaPq.verify(payload, signature, ctx.bot_card.sign_pkey)
    end
  end

  describe "verify_auth/2" do
    test "returns ok for correct token", ctx do
      start_worker!(ctx, auth_token: "s3cr3t")
      assert Worker.verify_auth(ctx.bot_card.user_hash, "s3cr3t") == :ok
    end

    test "returns invalid_auth_token for wrong token", ctx do
      start_worker!(ctx, auth_token: "s3cr3t")
      assert Worker.verify_auth(ctx.bot_card.user_hash, "wrong") == {:error, :invalid_auth_token}
    end

    test "returns no_auth_token_configured when nil", ctx do
      start_worker!(ctx)

      assert Worker.verify_auth(ctx.bot_card.user_hash, "anything") ==
               {:error, :no_auth_token_configured}
    end
  end

  describe "init/1" do
    test "refuses an identity not sealed for this server", ctx do
      other = EnigmaPq.generate_identity()
      sealed = Identity.seal_for_server(ctx.identity, nil, other.crypt_pkey)

      assert {:error, {:invalid_identity, _}} =
               start_supervised({Worker, init_arg(ctx, sealed)})

      refute Worker.running?(ctx.bot_card.user_hash)
    end
  end

  describe "format_status/1" do
    test "redacts identity from status", ctx do
      start_worker!(ctx)
      pid = Worker.whereis(ctx.bot_card.user_hash)
      status = :sys.get_status(pid)

      full = [limit: :infinity, printable_limit: :infinity]
      status_str = inspect(status, full)
      refute status_str =~ inspect(ctx.identity.sign_skey, full)
      refute status_str =~ inspect(ctx.identity.crypt_skey, full)
      assert status_str =~ ":redacted"
    end
  end

  defp start_worker!(ctx, opts \\ []) do
    sealed =
      Identity.seal_for_server(
        ctx.identity,
        Keyword.get(opts, :auth_token),
        ServerIdentity.get().crypt_pkey
      )

    start_supervised!({Worker, init_arg(ctx, sealed)})
  end

  defp init_arg(ctx, sealed),
    do: %{
      bot_hash: ctx.bot_card.user_hash,
      origin_hash: ctx.origin_card.user_hash,
      sealed: sealed
    }
end
