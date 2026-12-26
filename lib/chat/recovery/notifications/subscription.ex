defmodule Chat.Recovery.Notifications.Subscription do
  @moduledoc """
  One way to reach a wallet's owner: a channel (`kind`) and where it delivers
  (`target`: a Telegram chat id, a webhook URL or a `user_hash`). `secret` is a
  webhook's HMAC key. Local only: in no Electric shape and no sync.

  `target` and `secret` are delivery plumbing and never part of an answer.
  """

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "recovery_subscriptions" do
    field(:wallet, :string)
    field(:kind, :string)
    field(:target, :string, redact: true)
    field(:secret, :string, redact: true)

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @type t :: %__MODULE__{}
end
