defmodule Chat.Recovery.Notifications.StorageTest do
  @moduledoc """
  Subscriptions, the sent-log and Telegram links stay on the internal unit
  (`Chat.Repo`) when `Default` is another one (`unit_a`).

  Not async: the Default unit is one per VM.
  """

  use Chat.Test.PgPairCase, mode: :sandbox, async: false

  import Chat.Test.RecoveryNotificationFixtures
  import Chat.Test.RecoveryReleaseFixtures, only: [wallet: 0]

  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.SentLog
  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Recovery.Notifications.TelegramLinks
  alias Chat.Repo
  alias Ecto.Adapters.SQL.Sandbox

  @default_key {Chat.Storage.Default, :unit}

  setup do
    :ok = Sandbox.checkout(Repo)
    Sandbox.mode(Repo, {:shared, self()})
    default = :persistent_term.get(@default_key, nil)
    on_exit(fn -> :persistent_term.put(@default_key, default) end)
  end

  test "subscriptions, the sent-log and links survive a Default switch", %{unit_a: unit} do
    owner = wallet()
    id = subscribe_webhook(owner)

    log =
      Repo.insert!(%SentLog{
        key: "e:" <> id,
        subscription_id: id,
        event_id: "e",
        next_attempt_at: 1
      })

    {:ok, %{url: url}} = TelegramLinks.buy(owner.address, 1, "bot", 1_000)
    [_, code] = String.split(url, "start=")

    :persistent_term.put(@default_key, unit)

    assert [%{id: ^id}] = Notifications.list(owner.address)
    assert [%SentLog{key: key}] = Notifications.repo().all(SentLog)
    assert key == log.key
    assert {:ok, _wallet} = TelegramLinks.redeem(code, "42", 1_001)
    assert [_, _] = Repo.all(Subscription)
    assert [] == UnitARepo.all(Subscription)
  end
end
