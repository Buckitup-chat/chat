defmodule Chat.Data.ReviewOriginGateTest do
  @moduledoc """
  Origin gate for review ingest: when `review_access = invite_only`,
  new reviews require a scoped vouch for the author under
  `origins.<origin_hash>.reviews.write.` (direct) or a valid nonce.

  The gate runs in the `check` phase (before changeset validation).
  """
  use ChatWeb.DataCase, async: true, group: :ets_deferred

  import Chat.Test.ReviewFixtures
  import Chat.Test.ReviewGateFixtures

  alias Chat.Data.Review.OriginGate
  alias Chat.Data.Review.Validation
  alias Chat.Data.Types.ReviewWriteTokenNonceHash
  alias Chat.Data.User
  alias Phoenix.Sync.Writer.Operation

  setup do
    :ets.delete_all_objects(:buckitup_deferred_records)

    owner = User.generate_pq_identity("Owner")
    origin_identity = User.generate_pq_identity("CoffeeShop")
    author = User.generate_pq_identity("Reviewer")
    bot = User.generate_pq_identity("ReviewBot")

    owner_card = insert_user_card(owner)
    origin_card = insert_user_card(origin_identity)
    author_card = insert_user_card(author)
    bot_card = insert_user_card(bot)

    insert_origin(origin_identity, owner)

    {:ok,
     owner: owner,
     owner_hash: owner_card.user_hash,
     origin: origin_identity,
     origin_hash: origin_card.user_hash,
     author: author,
     author_hash: author_card.user_hash,
     bot: bot,
     bot_hash: bot_card.user_hash}
  end

  describe "open mode (default)" do
    test "accepts review without vouch", ctx do
      assert :ok == check_insert(ctx.author_hash, ctx.origin_hash)
    end
  end

  describe "invite_only mode" do
    setup ctx do
      set_review_access(ctx.origin_hash, "invite_only")
      :ok
    end

    test "rejects review without vouch", ctx do
      assert {:error, "not invited"} == check_insert(ctx.author_hash, ctx.origin_hash)
    end

    test "accepts with token-scoped vouch (reviews.write.<nonce>)", ctx do
      insert_origin_vouch(ctx.origin, ctx.origin_hash, ctx.author_hash, "reviews.write.tok_abc")
      assert :ok == check_insert(ctx.author_hash, ctx.origin_hash)
    end

    test "rejects broad reviews.write vouch (bot-level scope)", ctx do
      insert_origin_vouch(ctx.origin, ctx.origin_hash, ctx.author_hash, "reviews.write")
      assert {:error, "not invited"} == check_insert(ctx.author_hash, ctx.origin_hash)
    end

    test "accepts with 2-hop chain: origin→bot (reviews.write), bot→author (reviews.write.nonce)",
         ctx do
      insert_origin_vouch(ctx.origin, ctx.origin_hash, ctx.bot_hash, "reviews.write")

      insert_vouch(
        ctx.bot,
        ctx.bot_hash,
        ctx.author_hash,
        "origins.#{ctx.origin_hash}.reviews.write.some_nonce"
      )

      assert :ok == check_insert(ctx.author_hash, ctx.origin_hash)
    end

    test "rejects when reviewer vouch is tombstoned", ctx do
      insert_origin_vouch(ctx.origin, ctx.origin_hash, ctx.author_hash, "reviews.write.tok_abc",
        deleted_flag: true
      )

      assert {:error, "not invited"} == check_insert(ctx.author_hash, ctx.origin_hash)
    end

    test "exempts the origin identity itself", ctx do
      assert :ok == check_insert(ctx.origin_hash, ctx.origin_hash)
    end

    test "does not exempt the origin owner", ctx do
      assert {:error, "not invited"} == check_insert(ctx.owner_hash, ctx.origin_hash)
    end

    test "does not gate updates", ctx do
      operation = %Operation{
        operation: :update,
        data: %{"review_hash" => "rh", "author_hash" => ctx.author_hash}
      }

      assert :ok == Validation.check_review_gate(operation, %{})
    end
  end

  describe "nonce validation in check phase" do
    test "passes when no nonce in pop_context", ctx do
      assert :ok == check_insert(ctx.author_hash, ctx.origin_hash)
    end

    test "passes with valid bound token and its bind vouch", ctx do
      nonce = insert_bound_token(ctx.bot, ctx.origin_hash, ctx.author_hash)
      insert_bind_vouch(ctx.bot, ctx.origin_hash, ctx.author_hash, nonce)
      assert :ok == check_insert(ctx.author_hash, ctx.origin_hash, %{nonce: nonce})
    end

    test "rejects when token not found", ctx do
      assert {:error, "token not found"} ==
               check_insert(ctx.author_hash, ctx.origin_hash, %{nonce: "nonexistent"})
    end

    test "rejects when token already has review_hash", ctx do
      nonce =
        insert_bound_token(ctx.bot, ctx.origin_hash, ctx.author_hash,
          review_hash: random_review_hash()
        )

      assert {:error, "token already used"} ==
               check_insert(ctx.author_hash, ctx.origin_hash, %{nonce: nonce})
    end

    test "rejects when token is soft-deleted", ctx do
      nonce = insert_bound_token(ctx.bot, ctx.origin_hash, ctx.author_hash, deleted_flag: true)

      assert {:error, "token expired"} ==
               check_insert(ctx.author_hash, ctx.origin_hash, %{nonce: nonce})
    end

    test "rejects when token bound to different author", ctx do
      other = User.generate_pq_identity("Other")
      other_card = insert_user_card(other)
      nonce = insert_bound_token(ctx.bot, ctx.origin_hash, other_card.user_hash)

      assert {:error, "token mismatch"} ==
               check_insert(ctx.author_hash, ctx.origin_hash, %{nonce: nonce})
    end

    test "rejects when token belongs to different origin", ctx do
      other_origin = User.generate_pq_identity("OtherOrigin")
      other_origin_card = insert_user_card(other_origin)
      insert_origin(other_origin, ctx.owner)
      nonce = insert_bound_token(ctx.bot, other_origin_card.user_hash, ctx.author_hash)

      assert {:error, "token mismatch"} ==
               check_insert(ctx.author_hash, ctx.origin_hash, %{nonce: nonce})
    end

    # The link refused a token that still looks usable: someone else linked it in between
    test "link_rejection of a token that still checks out says it is already used", ctx do
      nonce = insert_bound_token(ctx.bot, ctx.origin_hash, ctx.author_hash)
      nonce_hash = ReviewWriteTokenNonceHash.from_nonce(nonce)

      assert OriginGate.link_rejection(nonce_hash, ctx.author_hash, ctx.origin_hash) ==
               "token already used"
    end

    test "link_rejection words a mismatched token like the gate does", ctx do
      other_card = "Other" |> User.generate_pq_identity() |> insert_user_card()
      nonce = insert_bound_token(ctx.bot, ctx.origin_hash, other_card.user_hash)
      nonce_hash = ReviewWriteTokenNonceHash.from_nonce(nonce)

      assert OriginGate.link_rejection(nonce_hash, ctx.author_hash, ctx.origin_hash) ==
               "token mismatch"
    end
  end
end
