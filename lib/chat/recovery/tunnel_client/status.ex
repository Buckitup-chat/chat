defmodule Chat.Recovery.TunnelClient.Status do
  @moduledoc """
  The state of one gateway tunnel as the owner's screen shows it, kept as the
  client's value in the registry (`Chat.Recovery.TunnelClients.states/0`).
  """

  @type t ::
          %{state: :connecting, next_attempt_at: DateTime.t() | nil}
          | %{state: :connected, since: DateTime.t()}
          | %{state: :refused, reason: String.t(), next_attempt_at: DateTime.t()}

  @doc "Not registered yet; `nil` while the first attempt runs"
  @spec connecting(DateTime.t() | nil) :: t()
  def connecting(next_attempt_at), do: %{state: :connecting, next_attempt_at: next_attempt_at}

  @doc "Registered from now on"
  @spec connected() :: t()
  def connected, do: %{state: :connected, since: DateTime.utc_now()}

  @doc "Down until `next_attempt_at`, with the gateway's `refusal` if it gave one"
  @spec down(String.t() | nil, DateTime.t()) :: t()
  def down(nil, next_attempt_at), do: connecting(next_attempt_at)

  def down(refusal, next_attempt_at),
    do: %{state: :refused, reason: refusal, next_attempt_at: next_attempt_at}

  @doc "Shows `status` for the gateway `url`; called by its client"
  @spec put(atom(), String.t(), t()) :: {t(), t()} | :error
  def put(registry, url, status), do: Registry.update_value(registry, url, fn _ -> status end)
end
