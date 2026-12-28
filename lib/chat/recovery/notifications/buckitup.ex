defmodule Chat.Recovery.Notifications.Buckitup do
  @moduledoc """
  The BuckitUp channel (`Chat.Recovery.Notifications.Channel`): alerts as
  end-to-end dialog messages from this server's KeyWitnessBot
  (`Chat.Pq.KeyWitnessBot`) to the owner's account (`target`, a `user_hash`).

  The bot passes the write gate like any user. While the gate refuses it,
  enrolment is refused and deliveries wait, attempts unspent.

  Every attempt of a delivery writes the same `message_id`, so a retry of one
  that was stored but not marked sent adds no second message.
  """

  @behaviour Chat.Recovery.Notifications.Channel

  alias Chat.Data.Types.DialogMessageId
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Recovery.Notifications.Buckitup.Message
  alias Chat.Recovery.Notifications.Delivery.SentLog

  @impl true
  def kind, do: "buckitup"

  @impl true
  def ready?, do: KeyWitnessBot.can_write?()

  @impl true
  def limits, do: %{within: :timer.seconds(15), per_wallet: :infinity}

  @impl true
  def deliver(%{id: id, target: user_hash}, payload, _now) do
    key = SentLog.key(payload.eventId, id)
    message_id = DialogMessageId.derive(key, SentLog.first_claimed_at(key))

    KeyWitnessBot.Dialog.send_text(user_hash, Message.render(payload), message_id)
  end
end
