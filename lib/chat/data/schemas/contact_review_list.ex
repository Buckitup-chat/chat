defmodule Chat.Data.Schemas.ContactReviewList do
  @moduledoc """
  Ecto schema for contact_review_list. The author's contact review passwords, encrypted for contacts.

  Like `review_list`, without the moderation proofs: a contact review is never moderated.

  `origin_hash` mirrors the referenced review's origin: it is set on create and never
  changes, hence its absence from the update changeset.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Chat.Data.Types.ContactReviewHash
  alias Chat.Data.Types.ContactReviewListSignHash
  alias Chat.Data.Types.UserHash
  alias Chat.Data.User

  @primary_key false

  @create_fields [
    :user_hash,
    :review_hash,
    :origin_hash,
    :password_b64,
    :deleted_flag,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]
  @create_required [
    :user_hash,
    :review_hash,
    :origin_hash,
    :password_b64,
    :deleted_flag,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]

  @update_fields [
    :password_b64,
    :deleted_flag,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]
  @update_required [
    :password_b64,
    :deleted_flag,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]

  schema "contact_review_list" do
    field(:user_hash, UserHash, primary_key: true)
    field(:review_hash, ContactReviewHash, primary_key: true)
    field(:origin_hash, UserHash)
    field(:password_b64, :binary)
    field(:deleted_flag, :boolean, default: false)
    field(:owner_timestamp, :integer)
    field(:sign_b64, :binary)
    field(:sign_hash, ContactReviewListSignHash)
  end

  def create_changeset(entry, attrs) do
    entry
    |> cast(attrs, @create_fields)
    |> validate_required(@create_required)
    |> unique_constraint([:user_hash, :review_hash], name: :contact_review_list_pkey)
  end

  def update_changeset(entry, attrs) do
    entry
    |> cast(attrs, @update_fields)
    |> validate_required(@update_required)
  end

  defimpl Chat.Data.User.Validation.TimestampedData, for: __MODULE__ do
    def existing_timestamp(%{owner_timestamp: timestamp}), do: timestamp
  end

  defimpl Chat.Data.Integrity.Signable, for: __MODULE__ do
    def signable_fields(entry) do
      entry
      |> Map.from_struct()
      |> Map.drop([:sign_b64, :sign_hash, :__meta__])
    end

    def signing_key(entry), do: User.get_card(entry.user_hash).sign_pkey

    def signature(entry), do: entry.sign_b64
  end
end
