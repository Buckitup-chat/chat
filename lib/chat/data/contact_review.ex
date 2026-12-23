defmodule Chat.Data.ContactReview do
  @moduledoc "Contact review context: reviews for the author's contacts only, in Postgres."

  import Chat.Db, only: [repo: 0]
  import Ecto.Query

  alias Chat.Data.ContactReview.Versioning
  alias Chat.Data.Schemas.ContactReview

  def get_contact_review(review_hash) do
    repo().get(ContactReview, review_hash)
  end

  def upsert_contact_review(changeset) do
    repo().insert(changeset,
      on_conflict: upsert_query(),
      conflict_target: :review_hash,
      allow_stale: true
    )
  end

  def insert_with_conflict(existing, new_review) do
    Versioning.handle_insert_with_conflict(repo(), existing, new_review)
  end

  def update_with_versioning(existing, new_review) do
    Versioning.handle_update_with_versioning(repo(), existing, new_review)
  end

  defp upsert_query do
    from(r in ContactReview,
      update: [
        set: [
          content_b64: fragment("EXCLUDED.content_b64"),
          deleted_flag: fragment("EXCLUDED.deleted_flag"),
          parent_sign_hash: fragment("EXCLUDED.parent_sign_hash"),
          owner_timestamp: fragment("EXCLUDED.owner_timestamp"),
          sign_b64: fragment("EXCLUDED.sign_b64"),
          sign_hash: fragment("EXCLUDED.sign_hash")
        ]
      ],
      where:
        is_nil(r.owner_timestamp) or
          r.owner_timestamp < fragment("EXCLUDED.owner_timestamp")
    )
  end
end
