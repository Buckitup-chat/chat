defmodule Chat.Repo.Migrations.AllowBuckitupRecoverySubscriptions do
  @moduledoc "The third kind of recovery subscription: a dialog message (`Notifications.Buckitup`)."

  use Ecto.Migration

  def up, do: allow("'telegram', 'webhook', 'buckitup'")

  def down do
    execute("DELETE FROM recovery_subscriptions WHERE kind = 'buckitup'")
    allow("'telegram', 'webhook'")
  end

  defp allow(kinds) do
    execute("ALTER TABLE recovery_subscriptions DROP CONSTRAINT rs_kind")

    execute(
      "ALTER TABLE recovery_subscriptions ADD CONSTRAINT rs_kind CHECK (kind IN (#{kinds}))"
    )
  end
end
