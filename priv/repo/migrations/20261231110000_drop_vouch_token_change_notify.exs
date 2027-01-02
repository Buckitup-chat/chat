defmodule Chat.Repo.Migrations.DropVouchTokenChangeNotify do
  use Ecto.Migration

  # Vouch token writes are announced in the VM (`Chat.Data.VouchToken.Changes`),
  # on whichever unit is the Default, so nobody listens to the database any more.
  def up do
    execute "DROP TRIGGER IF EXISTS vouch_token_changed_trigger ON vouch_tokens;"
    execute "DROP FUNCTION IF EXISTS notify_vouch_token_changed();"
  end

  def down do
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
end
