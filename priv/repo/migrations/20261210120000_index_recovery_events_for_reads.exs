defmodule Chat.Repo.Migrations.IndexRecoveryEventsForReads do
  @moduledoc "What the recovery read API looks events up by (`Chat.Recovery.ReadApi.Events`)."

  use Ecto.Migration

  def change do
    create index(:recovery_events, [:chain_id, "(args ->> 'id')"],
             name: :recovery_events_secret_idx
           )

    create index(:recovery_events, [:chain_id, "(args ->> 'owner')"],
             name: :recovery_events_owner_idx,
             where: "name = 'SecretAdded'"
           )

    create index(:recovery_events, [:chain_id, "(args ->> 'registrant')"],
             name: :recovery_events_registrant_idx,
             where: "name = 'StealthMetaAddressSet'"
           )
  end
end
