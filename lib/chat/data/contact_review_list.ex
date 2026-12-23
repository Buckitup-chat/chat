defmodule Chat.Data.ContactReviewList do
  @moduledoc "Per-author lists of contact review passwords in Postgres."

  import Chat.Db, only: [repo: 0]
  import Ecto.Query

  alias Chat.Data.Schemas.ContactReviewList

  def get_entry(user_hash, review_hash) do
    repo().get_by(ContactReviewList, user_hash: user_hash, review_hash: review_hash)
  end

  def upsert_entry(changeset) do
    repo().insert(changeset,
      on_conflict: upsert_query(),
      conflict_target: [:user_hash, :review_hash],
      allow_stale: true
    )
  end

  defp upsert_query do
    from(entry in ContactReviewList,
      update: [
        set: [
          password_b64: fragment("EXCLUDED.password_b64"),
          deleted_flag: fragment("EXCLUDED.deleted_flag"),
          owner_timestamp: fragment("EXCLUDED.owner_timestamp"),
          sign_b64: fragment("EXCLUDED.sign_b64"),
          sign_hash: fragment("EXCLUDED.sign_hash")
        ]
      ],
      where:
        is_nil(entry.owner_timestamp) or
          entry.owner_timestamp < fragment("EXCLUDED.owner_timestamp")
    )
  end
end
