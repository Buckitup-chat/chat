defmodule ChatWeb.ReviewTokenLinkIngestTest do
  @moduledoc """
  A review write token allows one review, decided at link time: the gate check
  runs before the transaction, so the token can change between check and apply
  (another review with the same nonce, a tombstone). Real ingest pipeline: a
  Writer multi is checked first, the token changes, then the multi is applied;
  batches go through `POST /electric/v1/ingest`.
  """
  use ChatWeb.ConnCase, async: true
  use ChatWeb.DataCase

  import Ecto.Query, only: [from: 2]
  import Chat.Test.ElectricIngestHelpers, only: [challenge_auth: 3]
  import Chat.Test.ElectricReviewIngestFixtures
  import Chat.Test.ReviewFixtures, only: [insert_user_card: 1]
  import Chat.Test.ReviewGateFixtures, only: [insert_bind_vouch: 4, insert_bound_token: 4]

  alias Chat.Challenge
  alias Chat.Data.ReviewWriteToken, as: TokenData
  alias Chat.Data.Schemas.Review
  alias Chat.Data.Schemas.ReviewWriteToken
  alias Chat.Data.Types.ReviewWriteTokenNonceHash
  alias Chat.Data.User
  alias Chat.Pq.Ingest
  alias Chat.Repo
  alias ChatWeb.Utils.IngestUtil
  alias Phoenix.Sync.Writer
  alias Phoenix.Sync.Writer.Format

  setup %{conn: conn} do
    ctx = review_ingest_parties(conn, :none)
    bot = User.generate_pq_identity("ReviewBot")
    insert_user_card(bot)

    nonce = insert_bound_token(bot, ctx.origin_hash, ctx.author_hash, [])
    insert_bind_vouch(bot, ctx.origin_hash, ctx.author_hash, nonce)

    Map.merge(ctx, %{bot: bot, nonce: nonce})
  end

  test "a second review with the same nonce is rejected at link time and not stored", ctx do
    {review_y, mutation_y, _} = build_review_mutation(ctx)
    checked_y = checked_multi(ctx, [mutation_y])

    {review_x, mutation_x, _} = build_review_mutation(ctx)
    assert post_reviews(ctx, [mutation_x]).status == 200

    assert {:error, _, %Writer.Error{message: "token already used"}, _} = apply_checked(checked_y)
    assert Repo.get(Review, review_x)
    refute Repo.get(Review, review_y)
    assert token(ctx.nonce).review_hash == review_x
  end

  test "a re-send of the same review is not refused by the link", ctx do
    {review_hash, mutation, _} = build_review_mutation(ctx)
    checked_again = checked_multi(ctx, [mutation])

    assert post_reviews(ctx, [mutation]).status == 200

    # The token stays with this review; the duplicate ends as the insert conflict
    assert {:error, _, %Ecto.Changeset{}, _} = apply_checked(checked_again)
    assert token(ctx.nonce).review_hash == review_hash
  end

  test "a batch of two reviews with one nonce gets a clean rejection", ctx do
    {review_a, mutation_a, _} = build_review_mutation(ctx)
    {review_b, mutation_b, _} = build_review_mutation(ctx)

    resp = post_reviews(ctx, [mutation_a, mutation_b])

    assert resp.status == 400
    assert resp.resp_body == "token already used"
    refute Repo.get(Review, review_a)
    refute Repo.get(Review, review_b)
    assert token(ctx.nonce).review_hash == nil
  end

  test "a batch carrying the same review twice is rejected cleanly, not with a crash", ctx do
    {review_hash, mutation, _} = build_review_mutation(ctx)

    # Both links succeed (the second is the same review), so their steps need distinct names
    resp = post_reviews(ctx, [mutation, mutation])

    assert resp.status == 422, resp.resp_body
    refute Repo.get(Review, review_hash)
    assert token(ctx.nonce).review_hash == nil
  end

  test "a token tombstoned after the check refuses the review", ctx do
    {review_hash, mutation, _} = build_review_mutation(ctx)
    checked = checked_multi(ctx, [mutation])

    tombstone_token(ctx.nonce)

    assert {:error, _, %Writer.Error{message: "token expired"}, _} = apply_checked(checked)
    refute Repo.get(Review, review_hash)
    assert token(ctx.nonce).review_hash == nil
  end

  # --- Helpers ---

  defp post_reviews(ctx, mutations) do
    {challenge_id, challenge} = Challenge.store()

    auth =
      challenge_id
      |> challenge_auth(challenge, ctx.author.sign_skey)
      |> Map.put("nonce", ctx.nonce)

    ctx.conn
    |> put_req_header("content-type", "application/json")
    |> post("/electric/v1/ingest", Jason.encode!(%{"auth" => auth, "mutations" => mutations}))
  end

  # The ingest Writer with its checks already run, as the controller builds it
  defp checked_multi(ctx, mutations) do
    {:ok, decoded} =
      IngestUtil.decode_mutation_fields(mutations, [], ~W[_pkey _cert _b64 _hashes])

    pop_context = ctx.author.sign_skey |> Ingest.self_pop() |> Map.put(:nonce, ctx.nonce)

    Writer.new()
    |> Ingest.config_writer(pop_context)
    |> Writer.to_multi(decoded, format: Format.TanstackDB)
  end

  defp apply_checked(multi), do: Writer.transaction(multi, Repo)

  defp tombstone_token(nonce) do
    nonce_hash = ReviewWriteTokenNonceHash.from_nonce(nonce)

    from(rwt in ReviewWriteToken, where: rwt.nonce_hash == ^nonce_hash)
    |> Repo.update_all(set: [deleted_flag: true])
  end

  defp token(nonce),
    do: nonce |> ReviewWriteTokenNonceHash.from_nonce() |> TokenData.get_review_write_token()
end
