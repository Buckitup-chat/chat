defmodule Chat.Recovery.ReadApi.Secret do
  @moduledoc """
  A secret and its recovery round as the contract holds them, folded from the
  secret's events in chain order (`project` of the TypeScript indexer).

  The round state is told by the clock and not by `RecoveryExpired`: the
  contract emits that one only when something next touches the round.
  """

  alias Chat.Recovery.Indexer.IndexedEvent

  @no_recipient "0x0000000000000000000000000000000000000000"
  @no_round %{active: false, recipient: @no_recipient, execute_after: 0, expires_at: 0}

  @type round_state :: :none | :voting | :time_lock | :window | :expired
  @type t :: %{
          id: String.t(),
          owner: String.t(),
          label: String.t(),
          threshold: non_neg_integer(),
          recovery_delay: non_neg_integer(),
          recovery_window: non_neg_integer(),
          version: non_neg_integer(),
          revoked: boolean(),
          round: non_neg_integer(),
          active: boolean(),
          recipient: String.t(),
          execute_after: non_neg_integer(),
          expires_at: non_neg_integer()
        }

  @doc "The secret after `events`, or `nil` if none of them added it"
  @spec project([IndexedEvent.t()]) :: t() | nil
  def project(events), do: Enum.reduce(events, nil, &apply_event/2)

  defp apply_event(%{name: name, args: args}, secret) do
    case name do
      "SecretAdded" ->
        (secret || Map.put(@no_round, :round, 0)) |> Map.merge(policy(args))

      _ when is_nil(secret) ->
        nil

      "Resharing" ->
        %{secret | version: args["new_version"], threshold: args["threshold"]}

      "RecoveryPolicyUpdated" ->
        %{
          secret
          | recovery_delay: args["recovery_delay"],
            recovery_window: args["recovery_window"]
        }

      "SecretRevoked" ->
        %{secret | revoked: true} |> Map.merge(@no_round)

      "RecoveryInitiated" ->
        secret |> Map.merge(@no_round) |> Map.merge(%{active: true, round: args["round"]})

      "RecoveryQuorumReached" ->
        %{
          secret
          | recipient: args["recipient"],
            execute_after: args["execute_after"],
            expires_at: args["expires_at"]
        }

      closed when closed in ["RecoveryCancelled", "RecoveryExpired"] ->
        Map.merge(secret, @no_round)

      _ ->
        secret
    end
  end

  defp policy(args) do
    %{
      id: args["id"],
      owner: args["owner"],
      label: args["label"],
      threshold: args["threshold"],
      recovery_delay: args["recovery_delay"],
      recovery_window: args["recovery_window"],
      version: args["version"],
      revoked: false
    }
  end

  @doc "The round's state at `now` (unix seconds), by the rule of the contract's `roundState`"
  @spec round_state(t(), integer()) :: round_state()
  def round_state(secret, now) do
    cond do
      not secret.active -> :none
      secret.recipient == @no_recipient -> :voting
      now < secret.execute_after -> :time_lock
      now < secret.expires_at -> :window
      true -> :expired
    end
  end

  @doc "Whether `account` (lowercase) may decrypt at `now`, by the rule of the contract's `canDecrypt`"
  @spec can_decrypt?(t(), String.t(), integer()) :: boolean()
  def can_decrypt?(secret, account, now) do
    cond do
      secret.revoked -> false
      account == secret.owner -> true
      true -> account == secret.recipient and round_state(secret, now) == :window
    end
  end
end
