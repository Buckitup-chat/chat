defmodule Chat.Repo.Migrations.CreateRecoveryNotifications do
  @moduledoc """
  External recovery notifications (`Chat.Recovery.Notifications`): the
  subscriptions this server sends to, the sent-log that keeps restarts
  and re-indexing from repeating an alert, and one-time Telegram link codes.

  Local to this server: a subscription is sent only by the server it was made
  on, so never add these tables to a publication, an Electric shape or a sync
  list.
  """

  use Ecto.Migration

  def up do
    execute("""
    CREATE TABLE recovery_subscriptions (
      id           UUID        NOT NULL PRIMARY KEY,
      wallet       TEXT        NOT NULL,
      kind         TEXT        NOT NULL,
      target       TEXT        NOT NULL,
      secret       TEXT,
      inserted_at  TIMESTAMPTZ NOT NULL,
      CONSTRAINT rs_wallet_format CHECK (wallet ~ '^0x[a-f0-9]{40}$'),
      CONSTRAINT rs_kind CHECK (kind IN ('telegram', 'webhook'))
    )
    """)

    execute("""
    CREATE UNIQUE INDEX recovery_subscriptions_target_idx
      ON recovery_subscriptions (wallet, kind, target)
    """)

    execute("""
    CREATE TABLE recovery_sent_log (
      key              TEXT        NOT NULL PRIMARY KEY,
      subscription_id  UUID        NOT NULL
        REFERENCES recovery_subscriptions (id) ON DELETE CASCADE,
      event_id         TEXT        NOT NULL,
      attempts         INTEGER     NOT NULL DEFAULT 0,
      next_attempt_at  BIGINT      NOT NULL,
      sent_at          BIGINT,
      inserted_at      TIMESTAMPTZ NOT NULL
    )
    """)

    execute("""
    CREATE INDEX recovery_sent_log_subscription_idx ON recovery_sent_log (subscription_id)
    """)

    execute("""
    CREATE TABLE recovery_telegram_links (
      code         TEXT   NOT NULL PRIMARY KEY,
      wallet       TEXT   NOT NULL,
      proof_ts     BIGINT NOT NULL,
      expires_at   BIGINT NOT NULL,
      redeemed_at  BIGINT
    )
    """)

    execute("""
    CREATE UNIQUE INDEX recovery_telegram_links_proof_idx
      ON recovery_telegram_links (wallet, proof_ts)
    """)
  end

  def down do
    drop(table(:recovery_telegram_links))
    drop(table(:recovery_sent_log))
    drop(table(:recovery_subscriptions))
  end
end
