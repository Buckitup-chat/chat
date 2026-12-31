defmodule Chat.Repo.Migrations.AddNodeIdToRecoveryNodeShares do
  @moduledoc """
  Each share names the node key it was made for, by the node's id
  (`Custodian.Store`, format 2). The rows already here get `''`, "not known":
  SQL cannot tell which key opens them. The node labels those its key opens
  when it starts (`Custodian.Store.NodeKey`).

  On a server that ran `CustodianNode.Isolation` chat's role does not own the
  table: run this as the node's role or a superuser.
  """

  use Ecto.Migration

  def up do
    execute("""
    ALTER TABLE recovery_node_shares
      ADD COLUMN node_id TEXT NOT NULL DEFAULT '',
      ADD CONSTRAINT rns_node_id_format CHECK (node_id ~ '^(n_[a-f0-9]{32})?$'),
      DROP CONSTRAINT recovery_node_shares_pkey,
      ADD PRIMARY KEY (secret_id, state, depositor, node_id)
    """)

    execute("DROP INDEX rns_one_promoted_per_secret_idx")

    execute("""
    CREATE UNIQUE INDEX rns_one_promoted_per_secret_idx
      ON recovery_node_shares (secret_id, node_id) WHERE state = 'promoted'
    """)

    execute("UPDATE recovery_node_meta SET store_format = 2")
  end

  # Fails if the store holds shares of one secret for two keys: it drops none
  def down do
    execute("DROP INDEX rns_one_promoted_per_secret_idx")

    execute("""
    CREATE UNIQUE INDEX rns_one_promoted_per_secret_idx
      ON recovery_node_shares (secret_id) WHERE state = 'promoted'
    """)

    execute("""
    ALTER TABLE recovery_node_shares
      DROP CONSTRAINT recovery_node_shares_pkey,
      DROP COLUMN node_id,
      ADD PRIMARY KEY (secret_id, state, depositor)
    """)

    execute("UPDATE recovery_node_meta SET store_format = 1")
  end
end
