defmodule ChatWeb.ElectricControllerReviewContactsOnlyTest do
  @moduledoc """
  HTTP ingest of a contacts-only review: the client sends `contacts_only_flag: true`, and its
  `review_list` row goes in with no moderation proof, even under pre-moderation.
  """
  use ChatWeb.ConnCase, async: true
  use ChatWeb.DataCase

  import Chat.Test.ElectricIngestHelpers,
    only: [post_ingest: 3, signature_and_hash: 3, to_base64: 1]

  import Chat.Test.ElectricReviewIngestFixtures

  alias Chat.Data.Review, as: ReviewData
  alias Chat.Data.ReviewList, as: ReviewListData
  alias Chat.Data.Schemas.ReviewList
  alias Chat.Data.Types.ReviewListSignHash

  setup %{conn: conn}, do: review_ingest_parties(conn, :pre)

  test "a contacts-only review and its list row go in without moderation", ctx do
    {review_hash, review_mutation, _} = build_review_mutation(ctx, contacts_only: true)

    conn = post_ingest(ctx.conn, %{"mutations" => [review_mutation]}, ctx.author.sign_skey)
    assert conn.status == 200, conn.resp_body
    assert %{contacts_only_flag: true} = ReviewData.get_review(review_hash)

    conn =
      post_ingest(
        ctx.conn,
        %{"mutations" => [review_list_mutation(ctx, review_hash)]},
        ctx.author.sign_skey
      )

    assert conn.status == 200, conn.resp_body
    assert ReviewListData.get_review_list_entry(ctx.author_hash, review_hash) != nil
  end

  test "an ordinary review still needs its proofs for the same row", ctx do
    {review_hash, review_mutation, _} = build_review_mutation(ctx)

    conn = post_ingest(ctx.conn, %{"mutations" => [review_mutation]}, ctx.author.sign_skey)
    assert conn.status == 200, conn.resp_body
    assert %{contacts_only_flag: false} = ReviewData.get_review(review_hash)

    conn =
      post_ingest(
        ctx.conn,
        %{"mutations" => [review_list_mutation(ctx, review_hash)]},
        ctx.author.sign_skey
      )

    assert conn.status in [400, 422], conn.resp_body
    assert ReviewListData.get_review_list_entry(ctx.author_hash, review_hash) == nil
  end

  defp review_list_mutation(ctx, review_hash) do
    rl = %ReviewList{
      user_hash: ctx.author_hash,
      review_hash: review_hash,
      origin_hash: ctx.origin_hash,
      password_b64: :crypto.strong_rand_bytes(48),
      deleted_flag: false,
      owner_timestamp: System.os_time(:millisecond)
    }

    {sign_b64, sign_hash} =
      signature_and_hash(rl, ctx.author.sign_skey, &ReviewListSignHash.from_binary/1)

    %{
      "type" => "insert",
      "modified" => %{
        "user_hash" => rl.user_hash,
        "review_hash" => review_hash,
        "origin_hash" => rl.origin_hash,
        "password_b64" => to_base64(rl.password_b64),
        "deleted_flag" => false,
        "owner_timestamp" => rl.owner_timestamp,
        "sign_b64" => to_base64(sign_b64),
        "sign_hash" => sign_hash
      },
      "syncMetadata" => %{"relation" => "review_list"}
    }
  end
end
