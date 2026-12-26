defmodule Chat.Repo.Migrations.NotifyVouchTokenChanges do
  use Ecto.Migration

  # A `vouched` gateway re-checks its tunnels on every vouch token change
  # (`Chat.Recovery.Gateway.Gating`). ALWAYS: rows applied by logical
  # replication fire it too.
  def up do
    execute """
    CREATE OR REPLACE FUNCTION notify_vouch_token_changed() RETURNS trigger AS $$
    BEGIN
      PERFORM pg_notify('vouch_token_changed', '');
      RETURN NULL;
    END;
    $$ LANGUAGE plpgsql;
    """

    execute """
    CREATE TRIGGER vouch_token_changed_trigger
      AFTER INSERT OR UPDATE OR DELETE ON vouch_tokens FOR EACH ROW
      EXECUTE FUNCTION notify_vouch_token_changed();
    """

    execute "ALTER TABLE vouch_tokens ENABLE ALWAYS TRIGGER vouch_token_changed_trigger;"
  end

  def down do
    execute "DROP TRIGGER IF EXISTS vouch_token_changed_trigger ON vouch_tokens;"
    execute "DROP FUNCTION IF EXISTS notify_vouch_token_changed();"
  end
end
