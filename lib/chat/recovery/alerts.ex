defmodule Chat.Recovery.Alerts do
  @moduledoc """
  In-app recovery alerts (`pq_recovery_services` § Notifications): one alert
  per on-chain event, named the same on every server that indexes the contract,
  and only while its round is live.

  Alerts are derived from the index alone, never from subscriptions, so every
  indexing server answers the same rows for the same blocks.
  """

  alias Chat.Recovery.ReadApi.Secret

  @types ~w(RECOVERY_STARTED QUORUM_REACHED)

  @type type :: String.t()
  @type event :: %{
          chain_id: pos_integer(),
          contract: String.t(),
          secret_id: String.t(),
          round: non_neg_integer(),
          type: type()
        }

  @doc """
  `chainId:contract:secretId:round:type`, with every value in lowercase hex or
  decimal, so the same on-chain event has the same id on every server.
  """
  @spec event_id(event()) :: String.t()
  def event_id(%{chain_id: chain_id, contract: contract, secret_id: id, round: round, type: type})
      when type in @types do
    [chain_id, String.downcase(contract), String.downcase(id), round, type]
    |> Enum.join(":")
  end

  @doc """
  Whether the secret's round may alert at `now` (unix seconds): state `Voting`
  or `TimeLock`, and its `expiresAt`, once set, not passed. A round that is
  over alerts nothing, also when its events are read days later.
  """
  @spec live?(Secret.t(), integer()) :: boolean()
  def live?(secret, now) do
    Secret.round_state(secret, now) in [:voting, :time_lock] and
      (secret.expires_at == 0 or now < secret.expires_at)
  end

  @doc """
  The alerts of `secret` at `now`: one per event of its live round, none for a
  round that is not live. Times not known yet (no quorum) are `nil`.
  """
  @spec of_secret(Secret.t(), pos_integer(), String.t(), integer()) :: [map()]
  def of_secret(secret, chain_id, contract, now) do
    if live?(secret, now) do
      secret
      |> types()
      |> Enum.map(&row(secret, chain_id, String.downcase(contract), &1))
    else
      []
    end
  end

  # The quorum sets the round's times; before it only the start happened
  defp types(secret) do
    if secret.execute_after == 0,
      do: ["RECOVERY_STARTED"],
      else: @types
  end

  defp row(secret, chain_id, contract, type) do
    event = %{
      chain_id: chain_id,
      contract: contract,
      secret_id: secret.id,
      round: secret.round,
      type: type
    }

    %{
      eventId: event_id(event),
      chainId: chain_id,
      contract: contract,
      secretId: secret.id,
      round: secret.round,
      type: type,
      executeAfter: known(secret.execute_after),
      expiresAt: known(secret.expires_at)
    }
  end

  defp known(0), do: nil
  defp known(time), do: time
end
