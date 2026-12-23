defmodule Chat.Repo.Migrations.CreateContactReview do
  @moduledoc """
  Reviews for the author's contacts only
  (docs/pq/reqs/reviews/pq_review_contacts_only.in_progress.md): the reviews, their archived
  versions and the per-author list of their passwords.

  A write token can be spent on a contact review too, so `review_write_tokens.review_hash`
  accepts the `crv_` prefix next to `rv_`.
  """

  use Ecto.Migration

  @tables ~w(contact_review contact_review_versions contact_review_list)

  def up do
    create_contact_review()
    create_versions()
    create_list()

    for table <- @tables do
      execute("ALTER TABLE #{table} ALTER COLUMN sign_b64 SET STORAGE EXTERNAL")

      execute("""
      DO $$ BEGIN
        ALTER PUBLICATION electric_publication_default ADD TABLE #{table};
      EXCEPTION WHEN duplicate_object THEN NULL;
      END $$;
      """)

      # Append-only guarantee, as for the review tables
      execute("REVOKE DELETE ON #{table} FROM PUBLIC")
    end

    replace_token_check("CHECK (review_hash IS NULL OR review_hash ~ '^c?rv_[a-f0-9]{128}$')")
  end

  def down do
    # NOT VALID: tokens already spent on a contact review stay spent
    replace_token_check(
      "CHECK (review_hash IS NULL OR review_hash ~ '^rv_[a-f0-9]{128}$') NOT VALID"
    )

    drop(table(:contact_review_list))
    drop(table(:contact_review))
    drop(table(:contact_review_versions))
  end

  defp create_contact_review do
    execute("""
    CREATE TABLE contact_review (
      review_hash TEXT PRIMARY KEY,
      origin_hash TEXT NOT NULL REFERENCES user_cards(user_hash) ON DELETE CASCADE,
      author_hash TEXT NOT NULL REFERENCES user_cards(user_hash) ON DELETE CASCADE,
      content_b64 BYTEA NOT NULL,
      deleted_flag BOOLEAN NOT NULL DEFAULT false,
      parent_sign_hash TEXT,
      owner_timestamp BIGINT NOT NULL,
      sign_b64 BYTEA NOT NULL,
      sign_hash TEXT NOT NULL,
      CONSTRAINT contact_review_review_hash_format CHECK (review_hash ~ '^crv_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_origin_hash_format CHECK (origin_hash ~ '^u_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_author_hash_format CHECK (author_hash ~ '^u_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_sign_hash_format CHECK (sign_hash ~ '^crvs_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_parent_sign_hash_format CHECK (parent_sign_hash IS NULL OR parent_sign_hash ~ '^crvs_[a-f0-9]{128}$')
    )
    """)

    execute("ALTER TABLE contact_review ALTER COLUMN content_b64 SET STORAGE EXTERNAL")
    execute("CREATE INDEX contact_review_origin_hash ON contact_review(origin_hash)")
    execute("CREATE INDEX contact_review_author_hash ON contact_review(author_hash)")
  end

  defp create_versions do
    execute("""
    CREATE TABLE contact_review_versions (
      review_hash TEXT NOT NULL,
      sign_hash TEXT NOT NULL,
      origin_hash TEXT NOT NULL REFERENCES user_cards(user_hash) ON DELETE CASCADE,
      author_hash TEXT NOT NULL REFERENCES user_cards(user_hash) ON DELETE CASCADE,
      content_b64 BYTEA NOT NULL,
      deleted_flag BOOLEAN NOT NULL DEFAULT false,
      parent_sign_hash TEXT,
      owner_timestamp BIGINT NOT NULL,
      sign_b64 BYTEA NOT NULL,
      PRIMARY KEY (review_hash, sign_hash),
      CONSTRAINT contact_review_versions_review_hash_format CHECK (review_hash ~ '^crv_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_versions_sign_hash_format CHECK (sign_hash ~ '^crvs_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_versions_origin_hash_format CHECK (origin_hash ~ '^u_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_versions_author_hash_format CHECK (author_hash ~ '^u_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_versions_parent_sign_hash_format CHECK (parent_sign_hash IS NULL OR parent_sign_hash ~ '^crvs_[a-f0-9]{128}$')
    )
    """)

    execute("ALTER TABLE contact_review_versions ALTER COLUMN content_b64 SET STORAGE EXTERNAL")

    execute(
      "CREATE INDEX contact_review_versions_parent_sign_hash ON contact_review_versions(parent_sign_hash)"
    )

    execute("""
    ALTER TABLE contact_review
      ADD CONSTRAINT contact_review_parent_sign_hash_fkey
      FOREIGN KEY (review_hash, parent_sign_hash)
      REFERENCES contact_review_versions(review_hash, sign_hash)
      ON DELETE RESTRICT
    """)
  end

  defp create_list do
    execute("""
    CREATE TABLE contact_review_list (
      user_hash TEXT NOT NULL REFERENCES user_cards(user_hash) ON DELETE CASCADE,
      review_hash TEXT NOT NULL,
      origin_hash TEXT NOT NULL REFERENCES user_cards(user_hash) ON DELETE CASCADE,
      password_b64 BYTEA NOT NULL,
      deleted_flag BOOLEAN NOT NULL DEFAULT false,
      owner_timestamp BIGINT NOT NULL,
      sign_b64 BYTEA NOT NULL,
      sign_hash TEXT NOT NULL,
      PRIMARY KEY (user_hash, review_hash),
      CONSTRAINT contact_review_list_user_hash_format CHECK (user_hash ~ '^u_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_list_review_hash_format CHECK (review_hash ~ '^crv_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_list_origin_hash_format CHECK (origin_hash ~ '^u_[a-f0-9]{128}$'),
      CONSTRAINT contact_review_list_sign_hash_format CHECK (sign_hash ~ '^crvls_[a-f0-9]{128}$')
    )
    """)

    execute("ALTER TABLE contact_review_list ALTER COLUMN password_b64 SET STORAGE EXTERNAL")
    execute("CREATE INDEX contact_review_list_origin_hash ON contact_review_list(origin_hash)")
  end

  defp replace_token_check(check) do
    execute("ALTER TABLE review_write_tokens DROP CONSTRAINT rwt_review_hash_format")
    execute("ALTER TABLE review_write_tokens ADD CONSTRAINT rwt_review_hash_format #{check}")
  end
end
