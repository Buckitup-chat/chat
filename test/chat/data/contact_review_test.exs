defmodule Chat.Data.ContactReviewTest do
  @moduledoc """
  `contact_review` (docs/pq/reqs/reviews/pq_review_contacts_only.in_progress.md): stored and
  versioned like a review, never moderated, and not interchangeable with a `review` row.
  """
  use ChatWeb.DataCase, async: true, group: :ets_deferred

  import Chat.Test.ContactReviewFixtures
  import Chat.Test.ReviewFixtures
  import Chat.Test.ReviewModerationFixtures

  alias Chat.Data.ContactReview, as: ContactReviewData
  alias Chat.Data.ContactReview.Validation
  alias Chat.Data.Integrity
  alias Chat.Data.Origin.Validation, as: OriginValidation
  alias Chat.Data.Review.Validation, as: ReviewValidation
  alias Chat.Data.Schemas.ContactReview
  alias Chat.Data.Schemas.ContactReviewVersion
  alias Chat.Data.Schemas.Review
  alias Chat.Data.Types.AnyReviewHash
  alias Chat.Data.User
  alias Chat.NetworkSynchronization.Electric.ShapeWriter

  describe "signature payload" do
    # Sorted by field name: author_hash, content_b64, deleted_flag, origin_hash,
    # owner_timestamp, parent_sign_hash, review_hash
    test "covers every field but the signature" do
      [author, origin] = for c <- ["a", "b"], do: "u_" <> String.duplicate(c, 128)
      review_hash = "crv_" <> String.duplicate("c", 128)

      review = %ContactReview{
        review_hash: review_hash,
        origin_hash: origin,
        author_hash: author,
        content_b64: "ct",
        deleted_flag: false,
        owner_timestamp: 1
      }

      expected =
        [author, "Y3Q=", "false", origin, "1", "null", review_hash]
        |> Enum.map_join(&(<<byte_size(&1)::32>> <> &1))

      assert Integrity.signature_payload(review) == expected
    end
  end

  describe "a row of one kind passed off as the other" do
    setup [:review_parties, :none_origin]

    test "a contact review is not accepted as a review", ctx do
      attrs = ctx.author |> build_contact_review(ctx.origin_hash) |> Map.from_struct()

      as_is = ReviewValidation.validate_review_insert(struct(Review, attrs))
      assert error_on?(as_is, :review_hash)

      renamed = %{
        attrs
        | review_hash: swap_prefix(attrs.review_hash, "crv_", "rv_"),
          sign_hash: swap_prefix(attrs.sign_hash, "crvs_", "rvs_")
      }

      cs = ReviewValidation.validate_review_insert(struct(Review, renamed))
      assert Keyword.keys(cs.errors) == [:sign_b64]
    end

    test "a review is not accepted as a contact review", ctx do
      attrs = ctx.author |> build_review(ctx.origin_hash) |> Map.from_struct()

      as_is = Validation.validate_insert(struct(ContactReview, attrs))
      assert error_on?(as_is, :review_hash)

      renamed = %{
        attrs
        | review_hash: swap_prefix(attrs.review_hash, "rv_", "crv_"),
          sign_hash: swap_prefix(attrs.sign_hash, "rvs_", "crvs_")
      }

      cs = Validation.validate_insert(struct(ContactReview, renamed))
      assert Keyword.keys(cs.errors) == [:sign_b64]
    end

    defp swap_prefix(hash, from, to), do: String.replace_prefix(hash, from, to)
  end

  describe "peer sync" do
    setup [:review_parties, :none_origin]

    test "an edit replaces the row and archives the previous version", ctx do
      review = insert_contact_review(ctx.author, ctx.origin_hash)
      edit = build_contact_review_edit(ctx.author, review)

      {:ok, _} = ShapeWriter.write(:contact_review, :update, edit)

      assert stored(review).sign_hash == edit.sign_hash
      assert archived(review) == [review.sign_hash]
    end

    test "a newer insert of a known hash replaces the row, an older one is only archived", ctx do
      review = insert_contact_review(ctx.author, ctx.origin_hash)
      newer = build_contact_review_edit(ctx.author, review)
      older = build_contact_review_edit(ctx.author, review, owner_timestamp: 1)

      {:ok, _} = ShapeWriter.write(:contact_review, :insert, newer)
      {:ok, _} = ShapeWriter.write(:contact_review, :insert, older)

      assert stored(review).sign_hash == newer.sign_hash
      assert archived(review) == Enum.sort([review.sign_hash, older.sign_hash])
    end

    for {label, shift} <- [newer: 1, older: -1] do
      @shift shift
      test "#{label} insert of a known hash by someone else is refused", ctx do
        review = insert_contact_review(ctx.author, ctx.origin_hash)
        ts = review.owner_timestamp + @shift
        foreign = build_contact_review_edit(ctx.owner, review, owner_timestamp: ts)

        cs = Validation.validate_insert(foreign)
        assert {"cannot change", _} = cs.errors[:author_hash]

        {:ok, _} = ShapeWriter.write(:contact_review, :insert, foreign)
        assert stored(review).sign_hash == review.sign_hash
        assert archived(review) == []
      end
    end

    test "a stale update and one not signed by the author are refused", ctx do
      review = insert_contact_review(ctx.author, ctx.origin_hash)

      stale =
        build_contact_review_edit(ctx.author, review, owner_timestamp: review.owner_timestamp)

      forged = %{build_contact_review_edit(ctx.author, review) | content_b64: "other"}

      {:ok, _} = ShapeWriter.write(:contact_review, :update, stale)
      {:ok, _} = ShapeWriter.write(:contact_review, :update, forged)

      assert stored(review).sign_hash == review.sign_hash
      assert archived(review) == []
    end

    test "waits for its origin" do
      {:ok, parties} = review_parties(%{})
      parties = Map.new(parties)
      review = build_contact_review(parties.author, parties.origin_hash)

      assert {:ok, :skipped_no_parent} = ShapeWriter.write(:contact_review, :insert, review)

      insert_origin(parties.origin_identity, parties.owner, :pre)
      assert {:ok, %ContactReview{}} = ShapeWriter.write(:contact_review, :insert, review)
    end
  end

  describe "moderation" do
    setup [:review_parties, :none_origin]

    test "a contact review is not pending, so the origin stays editable", ctx do
      insert_contact_review(ctx.author, ctx.origin_hash)
      refute OriginValidation.has_pending_reviews?(ctx.origin_hash)

      insert_review(ctx.author, ctx.origin_hash)
      assert OriginValidation.has_pending_reviews?(ctx.origin_hash)
    end
  end

  test "AnyReviewHash takes both kinds of review and nothing else" do
    for hash <- [random_review_hash(), random_contact_review_hash()] do
      assert AnyReviewHash.cast(hash) == {:ok, hash}
      assert AnyReviewHash.dump(hash) == {:ok, hash}
      assert AnyReviewHash.load(hash) == {:ok, hash}
    end

    other = "Other" |> User.generate_pq_identity() |> User.extract_pq_card()
    assert AnyReviewHash.cast(other.user_hash) == :error
    assert AnyReviewHash.cast(nil) == :error
  end

  # --- Helpers ---

  defp none_origin(ctx) do
    insert_origin(ctx.origin_identity, ctx.owner, :none)
    :ok
  end

  defp stored(review), do: ContactReviewData.get_contact_review(review.review_hash)

  defp archived(review) do
    from(v in ContactReviewVersion,
      where: v.review_hash == ^review.review_hash,
      select: v.sign_hash,
      order_by: v.sign_hash
    )
    |> Chat.Db.repo().all()
  end
end
