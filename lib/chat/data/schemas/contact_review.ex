defmodule Chat.Data.Schemas.ContactReview do
  @moduledoc """
  Ecto schema for contact_review: a review on an origin for the author's contacts only.

  Never moderated and never published. Same columns as `review`, so the `crv_` prefix of
  `review_hash` is what keeps a signature over one from passing for the other.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Chat.Data.Types.ContactReviewHash
  alias Chat.Data.Types.ContactReviewSignHash
  alias Chat.Data.Types.UserHash
  alias Chat.Data.User

  @primary_key {:review_hash, ContactReviewHash, []}

  @create_fields [
    :review_hash,
    :origin_hash,
    :author_hash,
    :content_b64,
    :deleted_flag,
    :parent_sign_hash,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]
  @create_required [
    :review_hash,
    :origin_hash,
    :author_hash,
    :content_b64,
    :deleted_flag,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]

  @update_fields [
    :content_b64,
    :deleted_flag,
    :parent_sign_hash,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]
  @update_required [
    :content_b64,
    :deleted_flag,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]

  schema "contact_review" do
    field(:origin_hash, UserHash)
    field(:author_hash, UserHash)
    field(:content_b64, :binary)
    field(:deleted_flag, :boolean, default: false)
    field(:parent_sign_hash, ContactReviewSignHash)
    field(:owner_timestamp, :integer)
    field(:sign_b64, :binary)
    field(:sign_hash, ContactReviewSignHash)
  end

  def create_changeset(review, attrs) do
    review
    |> cast(attrs, @create_fields)
    |> validate_required(@create_required)
    |> unique_constraint(:review_hash, name: :contact_review_pkey)
  end

  def update_changeset(review, attrs) do
    review
    |> cast(attrs, @update_fields)
    |> validate_required(@update_required)
  end

  defimpl Chat.Data.User.Validation.TimestampedData, for: __MODULE__ do
    def existing_timestamp(%{owner_timestamp: timestamp}), do: timestamp
  end

  defimpl Chat.Data.Integrity.Signable, for: __MODULE__ do
    def signable_fields(review) do
      review
      |> Map.from_struct()
      |> Map.drop([:sign_b64, :sign_hash, :__meta__])
    end

    def signing_key(review), do: User.get_card(review.author_hash).sign_pkey

    def signature(review), do: review.sign_b64
  end
end
