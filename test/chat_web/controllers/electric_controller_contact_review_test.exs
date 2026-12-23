defmodule ChatWeb.ElectricControllerContactReviewTest do
  @moduledoc """
  HTTP ingest of `contact_review` and `contact_review_list`: no moderation under any mode, the
  same admission as a `review`, and one write token for one review of either kind.
  """
  use ChatWeb.ConnCase, async: true
  use ChatWeb.DataCase

  import Chat.Test.ContactReviewFixtures
  import Chat.Test.ElectricIngestHelpers, only: [challenge_auth: 3]
  import Chat.Test.ElectricReviewIngestFixtures
  import Chat.Test.ReviewFixtures, only: [build_review: 2, insert_user_card: 1]

  import Chat.Test.ReviewGateFixtures,
    only: [insert_bind_vouch: 4, insert_bound_token: 3, set_review_access: 2]

  alias Chat.Challenge
  alias Chat.Data.ContactReviewList, as: ListData
  alias Chat.Data.ReviewWriteToken, as: TokenData
  alias Chat.Data.Schemas.ContactReview
  alias Chat.Data.Schemas.ContactReviewVersion
  alias Chat.Data.Schemas.Review
  alias Chat.Data.Types.ReviewWriteTokenNonceHash
  alias Chat.Data.User
  alias Chat.Repo

  for mode <- [:none, :post, :pre] do
    @mode mode
    test "a contact review and its list row go in under #{mode} moderation", %{conn: conn} do
      ctx = review_ingest_parties(conn, @mode)
      review = build_contact_review(ctx.author, ctx.origin_hash)
      entry = build_contact_review_list(ctx.author, review)

      assert_ingested(ctx, [insert_mutation(review)])
      assert_ingested(ctx, [insert_mutation(entry)])

      assert Repo.get(ContactReview, review.review_hash).sign_hash == review.sign_hash
      assert ListData.get_entry(ctx.author_hash, review.review_hash).sign_hash == entry.sign_hash
      refute Repo.get_by(Review, author_hash: ctx.author_hash)
    end
  end

  describe "edit" do
    setup %{conn: conn} do
      ctx = review_ingest_parties(conn, :pre)
      review = build_contact_review(ctx.author, ctx.origin_hash)
      assert_ingested(ctx, [insert_mutation(review)])
      Map.put(ctx, :review, review)
    end

    test "replaces the content and archives the previous version", ctx do
      edit = build_contact_review_edit(ctx.author, ctx.review)

      assert_ingested(ctx, [
        update_mutation(edit, [:content_b64, :deleted_flag, :parent_sign_hash])
      ])

      assert Repo.get(ContactReview, edit.review_hash).content_b64 == edit.content_b64
      assert [%{sign_hash: archived}] = Repo.all(ContactReviewVersion)
      assert archived == ctx.review.sign_hash
    end

    test "is refused when its parent is not the current version", ctx do
      edit = build_contact_review_edit(ctx.author, ctx.review, parent_sign_hash: nil)

      assert_refused(ctx, [update_mutation(edit, [:content_b64, :deleted_flag])])
      assert Repo.get(ContactReview, edit.review_hash).sign_hash == ctx.review.sign_hash
    end

    test "is refused from someone else", ctx do
      stranger = User.generate_pq_identity("Stranger")
      insert_user_card(stranger)
      edit = build_contact_review_edit(ctx.author, ctx.review)
      mutation = update_mutation(edit, [:content_b64, :deleted_flag, :parent_sign_hash])

      assert_refused(%{ctx | author: stranger}, [mutation])
      assert Repo.get(ContactReview, edit.review_hash).sign_hash == ctx.review.sign_hash
    end
  end

  test "a contact review sent as a review is refused", %{conn: conn} do
    ctx = review_ingest_parties(conn, :none)
    review = build_contact_review(ctx.author, ctx.origin_hash)

    assert_refused(ctx, [insert_mutation(review, "review")])
  end

  describe "invite_only origin" do
    setup %{conn: conn} do
      ctx = review_ingest_parties(conn, :none)
      set_review_access(ctx.origin_hash, "invite_only")
      bot = User.generate_pq_identity("ReviewBot")
      insert_user_card(bot)

      nonce = insert_bound_token(bot, ctx.origin_hash, ctx.author_hash)
      insert_bind_vouch(ctx.origin_identity, ctx.origin_hash, bot_hash(bot), nonce)
      insert_bind_vouch(bot, ctx.origin_hash, ctx.author_hash, nonce)

      Map.merge(ctx, %{
        nonce: nonce,
        contact_review: build_contact_review(ctx.author, ctx.origin_hash),
        review: build_review(ctx.author, ctx.origin_hash)
      })
    end

    test "refuses a contact review without a token", ctx do
      assert_refused(ctx, [insert_mutation(ctx.contact_review)])
    end

    test "a token spent on a contact review does not admit a review", ctx do
      assert_ingested(ctx, [insert_mutation(ctx.contact_review)], ctx.nonce)
      assert spent_on(ctx.nonce) == ctx.contact_review.review_hash

      resp = ingest(ctx, [insert_mutation(ctx.review)], ctx.nonce)
      assert {resp.status, resp.resp_body} == {400, "token already used"}
      refute Repo.get(Review, ctx.review.review_hash)
    end

    test "a token spent on a review does not admit a contact review", ctx do
      assert_ingested(ctx, [insert_mutation(ctx.review)], ctx.nonce)
      assert spent_on(ctx.nonce) == ctx.review.review_hash

      resp = ingest(ctx, [insert_mutation(ctx.contact_review)], ctx.nonce)
      assert {resp.status, resp.resp_body} == {400, "token already used"}
      refute Repo.get(ContactReview, ctx.contact_review.review_hash)
    end

    test "one batch cannot spend a token on both", ctx do
      mutations = Enum.map([ctx.review, ctx.contact_review], &insert_mutation/1)

      assert ingest(ctx, mutations, ctx.nonce).status == 400
      assert spent_on(ctx.nonce) == nil
    end

    defp bot_hash(bot), do: User.extract_pq_card(bot).user_hash

    defp spent_on(nonce) do
      nonce
      |> ReviewWriteTokenNonceHash.from_nonce()
      |> TokenData.get_review_write_token()
      |> Map.fetch!(:review_hash)
    end
  end

  # --- Helpers ---

  defp assert_ingested(ctx, mutations, nonce \\ nil) do
    resp = ingest(ctx, mutations, nonce)
    assert resp.status == 200, resp.resp_body
  end

  defp assert_refused(ctx, mutations) do
    resp = ingest(ctx, mutations, nil)
    assert resp.status in [400, 422], "#{resp.status}: #{resp.resp_body}"
  end

  defp ingest(ctx, mutations, nonce) do
    {challenge_id, challenge} = Challenge.store()
    auth = challenge_auth(challenge_id, challenge, ctx.author.sign_skey)
    auth = if nonce, do: Map.put(auth, "nonce", nonce), else: auth

    ctx.conn
    |> put_req_header("content-type", "application/json")
    |> post("/electric/v1/ingest", Jason.encode!(%{"auth" => auth, "mutations" => mutations}))
  end
end
