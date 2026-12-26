defmodule Chat.Recovery.Notifications.Telegram.Link do
  @moduledoc """
  A one-time code of a Telegram deep link: the chat that presses Start on it is
  subscribed for `wallet`. `proof_ts` is the `ts` of the signed text that
  bought it, unique per wallet, so one signature buys one code.
  """

  use Ecto.Schema

  @primary_key {:code, :string, autogenerate: false}

  schema "recovery_telegram_links" do
    field(:wallet, :string)
    field(:proof_ts, :integer)
    field(:expires_at, :integer)
    field(:redeemed_at, :integer)
  end

  @type t :: %__MODULE__{}
end
