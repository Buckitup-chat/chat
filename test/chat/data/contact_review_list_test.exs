defmodule Chat.Data.ContactReviewListTest do
  @moduledoc "`contact_review_list`: bound to an existing contact review, no moderation proofs."
  use ChatWeb.DataCase, async: true, group: :ets_deferred

  import Chat.Test.ContactReviewFixtures
  import Chat.Test.ReviewFixtures
  import Chat.Test.ReviewModerationFixtures

  alias Chat.Data.ContactReviewList, as: ListData
  alias Chat.Data.ContactReviewList.Validation
  alias Chat.Data.Schemas.ContactReviewList
  alias Chat.NetworkSynchronization.Electric.ShapeWriter

  setup :review_parties

  for mode <- [:none, :post, :pre] do
    @mode mode
    test "goes in under #{mode} moderation", ctx do
      review = contact_review(ctx, @mode)
      entry = build_contact_review_list(ctx.author, review)

      assert {:ok, %ContactReviewList{}} = ShapeWriter.write(:contact_review_list, :insert, entry)
      assert stored(entry).sign_hash == entry.sign_hash
    end
  end

  test "is bound to the review's author and origin", ctx do
    review = contact_review(ctx, :none)

    foreign = ctx.owner |> build_contact_review_list(review) |> Validation.validate_insert()
    assert Keyword.keys(foreign.errors) == [:user_hash]

    elsewhere =
      ctx.author
      |> build_contact_review_list(review, origin_hash: ctx.author_hash)
      |> Validation.validate_insert()

    assert Keyword.keys(elsewhere.errors) == [:origin_hash]
  end

  test "is refused with a signature that does not cover it", ctx do
    entry = build_contact_review_list(ctx.author, contact_review(ctx, :none))

    cs = Validation.validate_insert(%{entry | password_b64: "other"})
    assert Keyword.keys(cs.errors) == [:sign_b64]
  end

  test "waits for its review in peer sync, and is refused without one over HTTP", ctx do
    insert_origin(ctx.origin_identity, ctx.owner, :none)
    review = build_contact_review(ctx.author, ctx.origin_hash)
    entry = build_contact_review_list(ctx.author, review)

    assert {:ok, :skipped_no_parent} = ShapeWriter.write(:contact_review_list, :insert, entry)

    cs = Validation.validate(%ContactReviewList{}, Map.from_struct(entry), :insert)
    assert {"contact review does not exist", _} = cs.errors[:review_hash]
  end

  # List key rotation re-encrypts the password under a new key
  test "takes a newer password and refuses a stale one", ctx do
    review = contact_review(ctx, :none)
    entry = build_contact_review_list(ctx.author, review)
    {:ok, _} = ShapeWriter.write(:contact_review_list, :insert, entry)

    at = &build_contact_review_list(ctx.author, review, owner_timestamp: &1)
    rotated = at.(entry.owner_timestamp + 1)

    {:ok, _} = ShapeWriter.write(:contact_review_list, :update, rotated)
    {:ok, _} = ShapeWriter.write(:contact_review_list, :update, at.(entry.owner_timestamp))

    assert stored(entry).password_b64 == rotated.password_b64
  end

  defp contact_review(ctx, mode) do
    insert_origin(ctx.origin_identity, ctx.owner, mode)
    insert_contact_review(ctx.author, ctx.origin_hash)
  end

  defp stored(entry), do: ListData.get_entry(entry.user_hash, entry.review_hash)
end
