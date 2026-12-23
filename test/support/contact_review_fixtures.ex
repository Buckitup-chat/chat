defmodule Chat.Test.ContactReviewFixtures do
  @moduledoc """
  Signed `contact_review` and `contact_review_list` rows, and the ingest mutations a client
  would send for them. Parties and origins come from the review fixtures.
  """

  import Chat.Test.ElectricIngestHelpers, only: [to_base64: 1]
  import Chat.Test.ReviewFixtures, only: [sign_with_hash: 3]

  alias Chat.Data.Schemas.ContactReview
  alias Chat.Data.Schemas.ContactReviewList
  alias Chat.Data.Types.ContactReviewHash
  alias Chat.Data.Types.ContactReviewListSignHash
  alias Chat.Data.Types.ContactReviewSignHash
  alias Chat.Data.User
  alias Chat.NetworkSynchronization.Electric.ShapeWriter

  def random_contact_review_hash,
    do: :crypto.strong_rand_bytes(64) |> ContactReviewHash.from_binary()

  @doc "A signed contact review, not written. `attrs` override its fields."
  def build_contact_review(author, origin_hash, attrs \\ []) do
    %ContactReview{
      review_hash: random_contact_review_hash(),
      origin_hash: origin_hash,
      author_hash: User.extract_pq_card(author).user_hash,
      content_b64: :crypto.strong_rand_bytes(48),
      deleted_flag: false,
      owner_timestamp: System.os_time(:millisecond)
    }
    |> struct!(attrs)
    |> sign_with_hash(author.sign_skey, &ContactReviewSignHash.from_binary/1)
  end

  def insert_contact_review(author, origin_hash, attrs \\ []) do
    signed = build_contact_review(author, origin_hash, attrs)
    {:ok, _} = ShapeWriter.write(:contact_review, :insert, signed)
    signed
  end

  @doc "A signed edit of `review`, one tick newer. `attrs` override its fields."
  def build_contact_review_edit(author, review, attrs \\ []) do
    build_contact_review(
      author,
      review.origin_hash,
      Keyword.merge(
        [
          review_hash: review.review_hash,
          parent_sign_hash: review.sign_hash,
          owner_timestamp: review.owner_timestamp + 1
        ],
        attrs
      )
    )
  end

  @doc "A signed `contact_review_list` row for `review`, not written. `attrs` override its fields."
  def build_contact_review_list(author, review, attrs \\ []) do
    %ContactReviewList{
      user_hash: User.extract_pq_card(author).user_hash,
      review_hash: review.review_hash,
      origin_hash: review.origin_hash,
      password_b64: :crypto.strong_rand_bytes(48),
      deleted_flag: false,
      owner_timestamp: System.os_time(:millisecond)
    }
    |> struct!(attrs)
    |> sign_with_hash(author.sign_skey, &ContactReviewListSignHash.from_binary/1)
  end

  @doc "The ingest `insert` mutation of a signed row; `relation` defaults to the row's table."
  def insert_mutation(%schema{} = row, relation \\ nil) do
    %{
      "type" => "insert",
      "modified" => encode_fields(row, schema.__schema__(:fields)),
      "syncMetadata" => %{"relation" => relation || schema.__schema__(:source)}
    }
  end

  @doc "The ingest `update` mutation of a signed row, carrying `fields` and the signature."
  def update_mutation(%schema{} = row, fields) do
    %{
      "type" => "update",
      "original" => encode_fields(row, schema.__schema__(:primary_key)),
      "changes" => encode_fields(row, [:owner_timestamp, :sign_b64, :sign_hash | fields]),
      "syncMetadata" => %{"relation" => schema.__schema__(:source)}
    }
  end

  defp encode_fields(row, fields) do
    row
    |> Map.take(fields)
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
    |> Map.new(fn {field, value} -> encode_field(Atom.to_string(field), value) end)
  end

  defp encode_field(name, value) do
    if String.ends_with?(name, "_b64"), do: {name, to_base64(value)}, else: {name, value}
  end
end
