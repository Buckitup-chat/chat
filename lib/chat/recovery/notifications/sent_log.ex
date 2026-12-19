defmodule Chat.Recovery.Notifications.SentLog do
  @moduledoc """
  One row per event and subscription, keyed `event_id ":" subscription_id`, so
  one server never sends one event twice across restarts and re-indexing.

  `sent_at` is set once the channel took the message. Until then a failed
  attempt counts in `attempts` and pushes `next_attempt_at` (unix seconds) back.
  """

  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}

  schema "recovery_sent_log" do
    field(:subscription_id, :binary_id)
    field(:event_id, :string)
    field(:attempts, :integer, default: 0)
    field(:next_attempt_at, :integer)
    field(:sent_at, :integer)

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @type t :: %__MODULE__{}
end
