defmodule Chat.Repo.Migrations.CreateRecoveryNodeStore do
  @moduledoc """
  The custodian node's store (`Custodian.Store`). Local to this server: never
  add these tables to a publication, an Electric shape or a sync list.

  A later migration that changes them sets `recovery_node_meta.store_format`
  in the same transaction, together with `Custodian.Store`'s format.
  """

  use Ecto.Migration

  def up do
    execute("""
    CREATE TABLE recovery_node_shares (
      secret_id    TEXT        NOT NULL,
      state        TEXT        NOT NULL,
      depositor    TEXT        NOT NULL,
      version      BIGINT      NOT NULL,
      share_ecies  TEXT        NOT NULL,
      inserted_at  TIMESTAMPTZ NOT NULL,
      PRIMARY KEY (secret_id, state, depositor),
      CONSTRAINT rns_secret_id_format CHECK (secret_id ~ '^0x[a-f0-9]{64}$'),
      CONSTRAINT rns_depositor_format CHECK (depositor ~ '^0x[a-f0-9]{40}$'),
      CONSTRAINT rns_state CHECK (state IN ('staged', 'promoted')),
      CONSTRAINT rns_version CHECK (version >= 0)
    )
    """)

    execute("""
    CREATE UNIQUE INDEX rns_one_promoted_per_secret_idx
      ON recovery_node_shares (secret_id) WHERE state = 'promoted'
    """)

    execute("""
    CREATE TABLE recovery_node_nonces (
      nonce  TEXT   NOT NULL PRIMARY KEY,
      ts     BIGINT NOT NULL
    )
    """)

    execute("CREATE INDEX recovery_node_nonces_ts_idx ON recovery_node_nonces (ts)")

    execute("""
    CREATE TABLE recovery_node_meta (
      id            BOOLEAN NOT NULL PRIMARY KEY DEFAULT true CHECK (id),
      store_format  INTEGER NOT NULL,
      swept_before  BIGINT  NOT NULL DEFAULT 0
    )
    """)

    execute("INSERT INTO recovery_node_meta (store_format) VALUES (1)")
  end

  def down do
    drop(table(:recovery_node_meta))
    drop(table(:recovery_node_nonces))
    drop(table(:recovery_node_shares))
  end
end
