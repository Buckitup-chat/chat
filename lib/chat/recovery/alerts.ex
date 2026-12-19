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
  @live_states [:voting, :time_lock, :window]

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
  Whether the secret's round may alert at `now` (unix seconds): state `Voting`,
  `TimeLock` or `Window`, where the owner's cancel still closes the recipient's
  access. A round that is over alerts nothing, also when its events are read
  days later.
  """
  @spec live?(Secret.t(), integer()) :: boolean()
  def live?(secret, now), do: Secret.round_state(secret, now) in @live_states

  @doc """
  The alerts of `secret` at `now`: one per event of its live round, none for a
  round that is not live. In the window `QUORUM_REACHED` carries an
  `executeAfter` already passed. Times not known yet (no quorum) are `nil`.
  """
  @spec of_secret(Secret.t(), pos_integer(), String.t(), integer()) :: [map()]
  def of_secret(secret, chain_id, contract, now) do
    state = Secret.round_state(secret, now)

    if state in @live_states do
      state
      |> types()
      |> Enum.map(&row(secret, chain_id, String.downcase(contract), &1))
    else
      []
    end
  end

  # The quorum ends voting; before it only the start happened
  defp types(:voting), do: ["RECOVERY_STARTED"]
  defp types(_after_quorum), do: @types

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
