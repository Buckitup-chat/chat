defmodule Chat.Data.ReviewContactsOnlyTierTest do
  @moduledoc """
  A review keeps the tier it was inserted with
  (docs/pq/reqs/reviews/pq_review_contacts_only.in_progress.md). Validation refuses the other
  tier; past validation (a concurrent insert) the write refuses it too, archives nothing and
  reports the refusal.
  """
  use ChatWeb.DataCase, async: true, group: :ets_deferred

  import Chat.Test.ReviewFixtures
  import Chat.Test.ReviewModerationFixtures

  alias Chat.Data.Review, as: ReviewData
  alias Chat.Data.Review.Validation, as: ReviewValidation
  alias Chat.Data.Schemas.Review
  alias Chat.Data.Schemas.ReviewVersion

  setup [:review_parties]

  setup ctx do
    insert_origin(ctx.origin_identity, ctx.owner, :none)
    :ok
  end

  test "a newer insert of the same review_hash cannot change the tier", ctx do
    {review, public} = contacts_only_and_newer_public(ctx)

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
    assert untouched?(review)
  end

  test "the upsert refuses a row of the other tier and says so", ctx do
    {review, public} = contacts_only_and_newer_public(ctx)

    result =
      %Review{}
      |> Review.create_changeset(Map.from_struct(public))
      |> ReviewData.upsert_review()

    assert {:error, cs} = result
    assert error_on?(cs, :contacts_only_flag)
    assert untouched?(review)
  end

  test "a newer insert of the other tier is refused and archives nothing", ctx do
    {review, public} = contacts_only_and_newer_public(ctx)

    result = ReviewData.insert_review_with_conflict(stored(review), public)

    assert {:error, cs} = result
    assert error_on?(cs, :contacts_only_flag)
    assert untouched?(review)
    assert archived_flags(review.review_hash) == []
  end

  # Race: validated while no row existed, written after a newer contacts-only row landed
  test "an older insert of the other tier is refused and archives nothing", ctx do
    review_hash = random_review_hash()
    public = build_review(ctx.author, ctx.origin_hash, review_hash: review_hash, ts: 100)
    assert ReviewValidation.validate_review_insert(public).valid?

    review =
      insert_review(ctx.author, ctx.origin_hash,
        review_hash: review_hash,
        contacts_only: true,
        ts: 200
      )

    assert {:error, _} = ReviewData.insert_review_with_conflict(stored(review), public)
    assert untouched?(review)
    assert archived_flags(review_hash) == []
  end

  # --- Helpers ---

  test "an upsert that fails on its own changeset returns that error as is" do
    invalid = Review.create_changeset(%Review{}, %{})

    assert {:error, %Ecto.Changeset{valid?: false} = cs} = ReviewData.upsert_review(invalid)
    refute error_on?(cs, :contacts_only_flag)
  end

  defp contacts_only_and_newer_public(ctx) do
    review = insert_review(ctx.author, ctx.origin_hash, contacts_only: true)

    public =
      build_review(ctx.author, ctx.origin_hash,
        review_hash: review.review_hash,
        ts: review.owner_timestamp + 1
      )

    {review, public}
  end

  defp stored(review), do: ReviewData.get_review(review.review_hash)

  defp untouched?(review) do
    ts = review.owner_timestamp
    match?(%{contacts_only_flag: true, owner_timestamp: ^ts}, stored(review))
  end

  defp archived_flags(review_hash) do
    from(v in ReviewVersion, where: v.review_hash == ^review_hash, select: v.contacts_only_flag)
    |> Chat.Db.repo().all()
  end
end
