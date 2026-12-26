defmodule Chat.Recovery.Notifications.Channel do
  @moduledoc """
  A way to reach a subscription's owner, one module per `Subscription.kind`:
  `Chat.Recovery.Notifications.Telegram`, `Chat.Recovery.Notifications.Webhook`
  and `Chat.Recovery.Notifications.Buckitup`.

  `Chat.Recovery.Notifications.Delivery` runs one pass per channel and asks the
  channel whether it can send, how much of a pass it may take, and to deliver.
  """

  alias Chat.Recovery.Notifications.Buckitup
  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.Notifications.Webhook

  @typedoc """
  `within`: ms one delivery may take; `per_wallet`: deliveries of one wallet
  per pass, the rest wait for the next
  """
  @type limits :: %{within: pos_integer(), per_wallet: pos_integer() | :infinity}

  @doc "The `Subscription.kind` this channel delivers"
  @callback kind() :: String.t()

  @doc "Whether the channel can send now; until then its deliveries wait, attempts unspent"
  @callback ready?() :: boolean()

  @callback limits() :: limits()

  @doc "One attempt to deliver `payload` (`Delivery.Payload`) to the subscription at `now`"
  @callback deliver(Subscription.t(), payload :: map(), now :: integer()) ::
              :ok | {:error, term()}

  @doc "Every channel"
  @spec all() :: [module()]
  def all, do: [Telegram, Webhook, Buckitup]
end
