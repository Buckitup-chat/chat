defmodule Chat.Recovery.Notifications.Buckitup do
  @moduledoc """
  The BuckitUp channel (`Chat.Recovery.Notifications.Channel`): alerts as
  end-to-end dialog messages from this server's KeyWitnessBot
  (`Chat.Pq.KeyWitnessBot`) to the owner's account (`target`, a `user_hash`).

  The bot passes the write gate like any user. While the gate refuses it,
  enrolment is refused and deliveries wait, attempts unspent.
  """

  @behaviour Chat.Recovery.Notifications.Channel

  alias Chat.Pq.KeyWitnessBot
  alias Chat.Recovery.Notifications.Buckitup.Message

  @impl true
  def kind, do: "buckitup"

  @impl true
  def ready?, do: KeyWitnessBot.can_write?()

  @impl true
  def limits, do: %{within: :timer.seconds(15), per_wallet: :infinity}

  @impl true
  def deliver(%{target: user_hash}, payload, _now),
    do: KeyWitnessBot.Dialog.send_text(user_hash, Message.render(payload))
end
