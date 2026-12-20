defmodule Chat.Data.ReviewContactsOnlyTest do
  @moduledoc """
  The `to_contacts` tier (docs/pq/reqs/reviews/pq_review_contacts_only.in_progress.md): a review
  with `contacts_only_flag` gets `review_list` rows without moderation proofs, whatever the
  origin's mode, and nothing that would publish it is accepted.
  """
  use ChatWeb.DataCase, async: true, group: :ets_deferred

  import Chat.Test.ReviewFixtures
  import Chat.Test.ReviewModerationFixtures

  alias Chat.Data.Integrity
  alias Chat.Data.Origin.Validation, as: OriginValidation
  alias Chat.Data.Review, as: ReviewData
  alias Chat.Data.Review.Validation, as: ReviewValidation
  alias Chat.Data.ReviewPasswordCandidate.Promotion
  alias Chat.Data.ReviewPasswordCandidate.Validation, as: CandidateValidation
  alias Chat.Data.ReviewPostRight.Validation, as: PostRightValidation
  alias Chat.Data.ReviewPublicPassword, as: PublicPasswordData
  alias Chat.Data.ReviewPublicPassword.Validation, as: PublicPasswordValidation
  alias Chat.Data.ReviewRevokeRight.Validation, as: RevokeRightValidation
  alias Chat.Data.Schemas.Review
  alias Chat.Data.Schemas.ReviewPasswordCandidate
  alias Chat.Data.Schemas.ReviewPostRight
  alias Chat.Data.Schemas.ReviewPublicPassword
  alias Chat.Data.Schemas.ReviewRevokeRight
  alias Chat.Data.Schemas.ReviewVersion
  alias Chat.Data.Types.ReviewPostRightSignHash
  alias Chat.Data.Types.ReviewRevokeRightSignHash
  alias Chat.Data.User

  describe "signature payload" do
    @author "u_" <> String.duplicate("a", 128)
    @origin "u_" <> String.duplicate("b", 128)
    @review_hash "rv_" <> String.duplicate("c", 128)

    defp golden_review(flag) do
      %Review{
        review_hash: @review_hash,
        origin_hash: @origin,
        author_hash: @author,
        content_b64: "ct",
        contacts_only_flag: flag,
        deleted_flag: false,
        parent_sign_hash: nil,
        owner_timestamp: 1
      }
    end

    defp frames(values), do: Enum.map_join(values, &(<<byte_size(&1)::32>> <> &1))

    # Sorted by field name: author_hash, [contacts_only_flag,] content_b64, deleted_flag,
    # origin_hash, owner_timestamp, parent_sign_hash, review_hash
    test "an unset flag is left out, so reviews signed before it existed still verify" do
      expected = frames([@author, "Y3Q=", "false", @origin, "1", "null", @review_hash])

      assert Integrity.signature_payload(golden_review(false)) == expected
    end

    test "a set flag is signed" do
      expected = frames([@author, "true", "Y3Q=", "false", @origin, "1", "null", @review_hash])

      assert Integrity.signature_payload(golden_review(true)) == expected
    end
  end

  describe "review" do
    setup [:review_parties, :none_origin]

    test "is stored with its flag", ctx do
      review = insert_review(ctx.author, ctx.origin_hash, contacts_only: true)

      assert %{contacts_only_flag: true} = ReviewData.get_review(review.review_hash)
    end

    test "is not pending moderation, so the origin stays editable", ctx do
      insert_review(ctx.author, ctx.origin_hash, contacts_only: true)
      refute OriginValidation.has_pending_reviews?(ctx.origin_hash)

      insert_review(ctx.author, ctx.origin_hash)
      assert OriginValidation.has_pending_reviews?(ctx.origin_hash)
    end

    # Past validation (a concurrent insert): the write itself must not mix the tiers
    test "neither upsert replaces a row of the other tier", ctx do
      review = insert_review(ctx.author, ctx.origin_hash, contacts_only: true)
      existing = ReviewData.get_review(review.review_hash)

      public =
        build_review(ctx.author, ctx.origin_hash,
          review_hash: review.review_hash,
          ts: review.owner_timestamp + 1
        )

      {:ok, _} =
        %Review{}
        |> Review.create_changeset(Map.from_struct(public))
        |> ReviewData.upsert_review()

      {:ok, _} = ReviewData.insert_review_with_conflict(existing, public)

      assert %{contacts_only_flag: true, sign_hash: sign_hash} =
               ReviewData.get_review(review.review_hash)

      assert sign_hash == existing.sign_hash
    end

    test "flipping the flag of a signed review breaks its signature", ctx do
      flipped = %{
        build_review(ctx.author, ctx.origin_hash, contacts_only: true)
        | contacts_only_flag: false
      }

      cs = ReviewValidation.validate_review_insert(flipped)

      refute cs.valid?
      assert error_on?(cs, :sign_b64)
    end

    test "a newer insert of the same review_hash cannot change the tier", ctx do
      review = insert_review(ctx.author, ctx.origin_hash, contacts_only: true)

      public =
        build_review(ctx.author, ctx.origin_hash,
          review_hash: review.review_hash,
          ts: review.owner_timestamp + 1
        )

      cs = ReviewValidation.validate_review_insert(public)
      refute cs.valid?
      assert error_on?(cs, :contacts_only_flag)

      http =
        ReviewValidation.review_validate_with_versioning(
          %Review{},
          Map.from_struct(public),
          :insert
        )

      refute http.valid?
      assert error_on?(http, :contacts_only_flag)
    end

    test "an update keeps the flag, and its signature has to cover it", ctx do
      existing = ctx |> edited_review() |> elem(0)

      edit = fn flag ->
        build_review(ctx.author, ctx.origin_hash,
          review_hash: existing.review_hash,
          contacts_only: flag,
          parent_sign_hash: existing.sign_hash,
          ts: existing.owner_timestamp + 1
        )
      end

      kept = ReviewValidation.validate_review_update(existing, edit.(true))
      assert kept.valid?, inspect(kept.errors)
      assert Ecto.Changeset.get_field(kept, :contacts_only_flag) == true

      dropped = ReviewValidation.validate_review_update(existing, edit.(false))
      refute dropped.valid?
    end

    # The archived row must reproduce what the author signed
    test "an archived version keeps the flag", ctx do
      {existing, edit} = edited_review(ctx)

      {:ok, _} = ReviewData.update_review_with_versioning(existing, edit)

      versions = from(v in ReviewVersion, where: v.review_hash == ^existing.review_hash)

      assert [%{contacts_only_flag: true, sign_hash: archived}] = Chat.Db.repo().all(versions)
      assert archived == existing.sign_hash
    end
  end

  describe "review_list" do
    setup :review_parties

    for mode <- [:none, :post, :pre] do
      @mode mode

      test "goes in without moderation proofs under #{mode} moderation", ctx do
        ctx = contacts_only_review(ctx, @mode)

        cs = validate_review_list_insert(ctx, [])

        assert cs.valid?, inspect(cs.errors)
      end
    end

    # Each proof under the mode that would otherwise require it
    for {field, mode, forge} <- [
          {:review_password_sign_hash, :none, &random_password_sign_hash/0},
          {:post_right_sign_hash, :pre, &random_post_sign_hash/0},
          {:revoke_right_sign_hash, :post, &random_revoke_sign_hash/0}
        ] do
      @field field
      @mode mode
      @forge forge

      test "refuses a #{field} under #{mode} moderation", ctx do
        ctx = contacts_only_review(ctx, @mode)

        cs = validate_review_list_insert(ctx, [{@field, @forge.()}])

        refute cs.valid?
        assert {"must be null: the review is for contacts only", _} = cs.errors[@field]
      end
    end

    test "is still bound to the review's author and origin", ctx do
      ctx = contacts_only_review(ctx, :none)
      other = "Other" |> User.generate_pq_identity() |> User.extract_pq_card()

      cs = validate_review_list_insert(ctx, origin_hash: other.user_hash)

      refute cs.valid?
      assert error_on?(cs, :origin_hash)
    end
  end

  describe "never published" do
    setup :review_parties
    setup ctx, do: {:ok, contacts_only_review(ctx, :none)}

    test "a password candidate is refused", ctx do
      changes =
        ctx
        |> public_password()
        |> Map.from_struct()

      cs = CandidateValidation.candidate_validate(%ReviewPasswordCandidate{}, changes, :insert)

      refute cs.valid?
      assert error_on?(cs, :review_hash)
    end

    test "promotion refuses it even past ingest", ctx do
      candidate =
        build_candidate(ctx.author, ctx.review, ctx.origin_hash, ctx.review.review_password)

      assert {:error, "review is for contacts only"} = Promotion.promote_candidate(candidate)

      assert {:error, "review is for contacts only"} =
               Promotion.complete_promotion(ctx.review.review_hash)

      assert PublicPasswordData.get_latest_for_review(ctx.review.review_hash) == nil
    end

    test "a public password is refused from peers and from the origin", ctx do
      rp = public_password(ctx)

      peer = PublicPasswordValidation.validate_review_public_password_insert(rp)
      refute peer.valid?
      assert error_on?(peer, :review_hash)

      origin =
        PublicPasswordValidation.validate_origin_moderate(
          %ReviewPublicPassword{},
          Map.from_struct(rp),
          :insert
        )

      refute origin.valid?
      assert error_on?(origin, :review_hash)
    end

    for {label, schema, hash_fn, validate} <- [
          {"post", ReviewPostRight, &ReviewPostRightSignHash.from_binary/1,
           &PostRightValidation.validate_post_right_insert/1},
          {"revoke", ReviewRevokeRight, &ReviewRevokeRightSignHash.from_binary/1,
           &RevokeRightValidation.validate_revoke_right_insert/1}
        ] do
      @schema schema
      @hash_fn hash_fn
      @validate validate

      test "a #{label} right is refused", ctx do
        cs =
          ctx.author
          |> build_right(ctx.review, ctx.origin_hash, @schema, @hash_fn)
          |> @validate.()

        refute cs.valid?
        assert error_on?(cs, :review_hash)
      end
    end
  end

  # --- Helpers ---

  defp none_origin(ctx) do
    insert_origin(ctx.origin_identity, ctx.owner, :none)
    :ok
  end

  defp contacts_only_review(ctx, mode) do
    insert_origin(ctx.origin_identity, ctx.owner, mode)
    Map.put(ctx, :review, insert_review(ctx.author, ctx.origin_hash, contacts_only: true))
  end

  # A stored contacts-only review and a signed edit of it
  defp edited_review(ctx) do
    review = insert_review(ctx.author, ctx.origin_hash, contacts_only: true)
    existing = ReviewData.get_review(review.review_hash)

    edit =
      build_review(ctx.author, ctx.origin_hash,
        review_hash: existing.review_hash,
        contacts_only: true,
        parent_sign_hash: existing.sign_hash,
        ts: existing.owner_timestamp + 1
      )

    {existing, edit}
  end

  defp public_password(ctx) do
    build_public_password(ctx.author, ctx.review, ctx.origin_hash,
      password_b64: ctx.review.review_password
    )
  end
end
