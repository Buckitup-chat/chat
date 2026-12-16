defmodule Chat.Repo.Migrations.CreateRecoveryIndex do
  @moduledoc """
  The recovery indexer's tables (`Chat.Recovery.Indexer`). Local to this
  server: every server reads the chain itself, so never add them to a
  publication, an Electric shape or a sync list.
  """

  use Ecto.Migration

  def up do
    execute("""
    CREATE TABLE recovery_events (
      chain_id         BIGINT  NOT NULL,
      tx_hash          TEXT    NOT NULL,
      log_index        BIGINT  NOT NULL,
      address          TEXT    NOT NULL,
      name             TEXT    NOT NULL,
      block_number     BIGINT  NOT NULL,
      block_timestamp  BIGINT  NOT NULL,
      args             JSONB   NOT NULL,
      PRIMARY KEY (chain_id, tx_hash, log_index),
      CONSTRAINT re_tx_hash_format CHECK (tx_hash ~ '^0x[a-f0-9]{64}$'),
      CONSTRAINT re_address_format CHECK (address ~ '^0x[a-f0-9]{40}$')
    )
    """)

    execute("""
    CREATE INDEX recovery_events_position_idx
      ON recovery_events (chain_id, block_number, log_index)
    """)

    execute("""
    CREATE TABLE recovery_index_cursor (
      chain_id                 BIGINT NOT NULL,
      secret_recovery_address  TEXT   NOT NULL,
      key_registry_address     TEXT   NOT NULL,
      start_block              BIGINT NOT NULL,
      indexed_block            BIGINT,
      head_block               BIGINT NOT NULL,
      PRIMARY KEY (chain_id, secret_recovery_address, key_registry_address, start_block)
    )
    """)
  end

  def down do
    drop(table(:recovery_index_cursor))
    drop(table(:recovery_events))
  end
end
