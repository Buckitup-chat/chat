defmodule Chat.ReviewBot.TokenBinderRefusalsTest do
  @moduledoc "`TokenBinder.bind/3` refusals, and what a bot with partial device vouches passes on."
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReadGateHelpers, only: [identity_with_card: 1, put_gate: 2]

  import Chat.Test.ReviewBotFixtures,
    only: [setup_origin_with_bot: 0, start_bot!: 1, start_bot_registry!: 0, stop_bot!: 1]

  import Chat.Test.TokenBinderHelpers

  alias Chat.Data.Types.UserHash
  alias Chat.ReviewBot.TokenBinder
  alias Chat.ReviewBot.TokenCreator

  setup do
    :ets.delete_all_objects(:buckitup_deferred_records)
    start_bot_registry!()
    ctx = setup_origin_with_bot()
    start_bot!(ctx)
    ctx
  end

  describe "refusals" do
    test "token not found", ctx do
      assert {:error, :token_not_found} = bind(ctx, TokenCreator.generate_nonce(), ctx.reviewer)
    end

    test "soft-deleted token", ctx do
      nonce = create!(ctx)
      update_token!(nonce, deleted_flag: true)

      assert {:error, :token_deleted} = bind(ctx, nonce, ctx.reviewer)
    end

    test "reviewer without card", ctx do
      nonce = create!(ctx)
      unknown_hash = 64 |> :crypto.strong_rand_bytes() |> UserHash.from_binary()

      assert {:error, :reviewer_not_found} =
               TokenBinder.bind(nonce, unknown_hash, pop(ctx.reviewer))
    end

    test "invalid PoP", ctx do
      nonce = create!(ctx)
      {other, _card} = identity_with_card("Other")

      assert {:error, :invalid_pop} =
               TokenBinder.bind(nonce, ctx.reviewer_card.user_hash, pop(other))
    end

    test "bot not running", ctx do
      nonce = create!(ctx)
      stop_bot!(ctx.bot_hash)

      assert {:error, :bot_not_running} = bind(ctx, nonce, ctx.reviewer)
    end

    test "bot origin vouch tombstoned", ctx do
      nonce = create!(ctx)
      tombstone_vouches!(ctx.bot_hash, "origins.#{ctx.origin_hash}.reviews.write")

      assert {:error, :no_bot_origin_vouch} = bind(ctx, nonce, ctx.reviewer)
    end

    test "bot device vouch tombstoned", ctx do
      nonce = create!(ctx)
      tombstone_vouches!(ctx.bot_hash, "device.%")

      assert {:error, :no_bot_device_vouch} = bind(ctx, nonce, ctx.reviewer)
    end

    test "with the gate on, a review shape the owner's chain does not give the bot", ctx do
      nonce = create!(ctx, order_hash())
      put_gate(:guarded, ctx.owner_card)
      tombstone_vouches!(ctx.bot_hash, device_kind(:review_list))

      assert {:error, :no_bot_device_vouch} = bind(ctx, nonce, ctx.reviewer)
    end

    test "with the gate on, the owner's broad vouch gives the bot every shape", ctx do
      nonce = create!(ctx, order_hash())
      put_gate(:guarded, ctx.owner_card)
      # never vouched per shape: a tombstoned one would revoke that shape
      delete_vouches!(ctx.bot_hash, device_kind("%"))
      broad_vouch!(ctx)

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
    end

    test "a broad device vouch is enough", ctx do
      nonce = create!(ctx, order_hash())
      tombstone_vouches!(ctx.bot_hash, "device.%")

      broad_vouch!(ctx)

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
    end
  end

  describe "a bot vouched for part of the guest shapes" do
    # A bot vouched before a shape joined the guest set still binds
    test "binds, passing on only the shapes it holds", ctx do
      tombstone_vouches!(ctx.bot_hash, device_kind(:file))
      nonce = create!(ctx, order_hash())

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      assert guest_vouch?(ctx, :review_list, ctx.reviewer_card.user_hash)
      refute guest_vouch?(ctx, :file, ctx.reviewer_card.user_hash)
    end

    test "binds without the contact review shapes, though it holds every review one", ctx do
      for shape <- [:contact_review, :contact_review_list],
          do: tombstone_vouches!(ctx.bot_hash, device_kind(shape))

      nonce = create!(ctx, order_hash())

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      refute guest_vouch?(ctx, :contact_review, ctx.reviewer_card.user_hash)
    end

    test "with the gate on, passes on only what the owner's chain gives it", ctx do
      put_gate(:guarded, ctx.owner_card)
      tombstone_vouches!(ctx.bot_hash, device_kind(:user_storage))
      nonce = create!(ctx, order_hash())

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      refute guest_vouch?(ctx, :user_storage, ctx.reviewer_card.user_hash)
      assert guest_vouch?(ctx, :dialog_messages, ctx.reviewer_card.user_hash)
    end
  end
end
