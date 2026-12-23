defmodule Chat.Data.ContactReviewPublicationTest do
  @moduledoc "No row that would publish or moderate a review is accepted for a contact review."
  use ChatWeb.DataCase, async: true, group: :ets_deferred

  import Chat.Test.ContactReviewFixtures
  import Chat.Test.ReviewFixtures
  import Chat.Test.ReviewModerationFixtures

  alias Chat.Data.ReviewList.Validation, as: ReviewListValidation
  alias Chat.Data.ReviewPasswordCandidate.Validation, as: CandidateValidation
  alias Chat.Data.ReviewPostRight.Validation, as: PostRightValidation
  alias Chat.Data.ReviewPublicPassword.Validation, as: PublicPasswordValidation
  alias Chat.Data.ReviewRevokeRight.Validation, as: RevokeRightValidation
  alias Chat.Data.Schemas.ReviewPasswordCandidate
  alias Chat.Data.Schemas.ReviewPostRight
  alias Chat.Data.Schemas.ReviewPublicPassword
  alias Chat.Data.Schemas.ReviewRevokeRight
  alias Chat.Data.Types.ReviewPostRightSignHash
  alias Chat.Data.Types.ReviewRevokeRightSignHash

  setup :review_parties

  setup ctx do
    insert_origin(ctx.origin_identity, ctx.owner, :none)
    review = insert_contact_review(ctx.author, ctx.origin_hash)
    password = build_public_password(ctx.author, review, ctx.origin_hash)
    {:ok, review: review, password: password}
  end

  test "a password candidate is refused", ctx do
    %ReviewPasswordCandidate{}
    |> CandidateValidation.candidate_validate(Map.from_struct(ctx.password), :insert)
    |> assert_refused()
  end

  test "a public password is refused from peers and from the origin", ctx do
    ctx.password
    |> PublicPasswordValidation.validate_review_public_password_insert()
    |> assert_refused()

    %ReviewPublicPassword{}
    |> PublicPasswordValidation.validate_origin_moderate(Map.from_struct(ctx.password), :insert)
    |> assert_refused()
  end

  test "post and revoke rights are refused", ctx do
    ctx.author
    |> build_right(
      ctx.review,
      ctx.origin_hash,
      ReviewPostRight,
      &ReviewPostRightSignHash.from_binary/1
    )
    |> PostRightValidation.validate_post_right_insert()
    |> assert_refused()

    ctx.author
    |> build_right(
      ctx.review,
      ctx.origin_hash,
      ReviewRevokeRight,
      &ReviewRevokeRightSignHash.from_binary/1
    )
    |> RevokeRightValidation.validate_revoke_right_insert()
    |> assert_refused()
  end

  test "a row of the moderated review_list is refused", ctx do
    ctx.author
    |> build_review_list(ctx.review, [])
    |> ReviewListValidation.validate_review_list_insert()
    |> assert_refused()
  end

  defp assert_refused(changeset) do
    refute changeset.valid?
    assert error_on?(changeset, :review_hash)
  end
end
