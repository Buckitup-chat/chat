defmodule Chat.Test.RecoveryAlertFixtures do
  @moduledoc """
  Indexed events of made-up secrets and rounds, for the in-app alerts: saved as
  the indexer saves them, under the deployment of `Chat.Test.RecoveryChain`.
  """

  alias Chat.Recovery.Indexer.CaughtUp
  alias Chat.Recovery.Indexer.Store
  alias Chat.Repo
  alias Chat.Test.RecoveryChain
  alias Custodian.Test.ReleaseFixtures

  @doc """
  Saves `events` (from the builders below) as the index of blocks `range`, and
  that as all there is on the chain
  """
  def index(events, range \\ 1..1_000) do
    rows = Enum.filter(events, &(&1.block_number in range))
    :ok = Store.save(Repo, RecoveryChain.deployment(1), rows, range, range.last)

    ExUnit.Callbacks.on_exit(&CaughtUp.forget/0)
    CaughtUp.mark(Repo)
  end

  @doc "The events of a secret `owner` added, then of each round `rounds` describes"
  def secret_events(owner, id, rounds) do
    [{"SecretAdded", added_args(owner, id)} | Enum.flat_map(rounds, &round_events(id, &1))]
    |> Enum.with_index(1)
    |> Enum.map(fn {{name, args}, index} -> event(name, args, block(id, index)) end)
  end

  @doc """
  A round: `{round, :voting}`, `{round, {:quorum, execute_after, expires_at}}`,
  `{round, :cancelled}` (cancelled after its quorum), or `:revoked`.
  """
  def round_events(id, round) do
    case round do
      :revoked ->
        [{"SecretRevoked", %{"id" => id}}]

      {number, :voting} ->
        [initiated(id, number)]

      {number, {:quorum, execute_after, expires_at}} ->
        [initiated(id, number), quorum(id, number, execute_after, expires_at)]

      {number, :cancelled} ->
        [initiated(id, number), quorum(id, number, 1, 2), {"RecoveryCancelled", %{"id" => id}}]
    end
  end

  def secret_id, do: ReleaseFixtures.secret_id()

  defp initiated(id, round), do: {"RecoveryInitiated", %{"id" => id, "round" => round}}

  defp quorum(id, round, execute_after, expires_at) do
    {"RecoveryQuorumReached",
     %{
       "id" => id,
       "round" => round,
       "recipient" => "0x" <> String.duplicate("c3", 20),
       "execute_after" => execute_after,
       "expires_at" => expires_at
     }}
  end

  defp added_args(owner, id) do
    %{
      "id" => id,
      "owner" => owner,
      "label" => "label",
      "threshold" => 2,
      "recovery_delay" => 3600,
      "recovery_window" => 3600,
      "version" => 1
    }
  end

  # Each secret in its own blocks, its events in order
  defp block(id, index), do: rem(:erlang.phash2(id), 90) * 10 + index

  defp event(name, args, block_number) do
    %{
      chain_id: RecoveryChain.deployment().chain_id,
      tx_hash:
        "0x" <> Base.encode16(:crypto.hash(:sha256, "#{args["id"]}#{block_number}"), case: :lower),
      log_index: 0,
      address: RecoveryChain.deployment().secret_recovery_address,
      name: name,
      block_number: block_number,
      block_timestamp: RecoveryChain.block_timestamp(block_number),
      args: args
    }
  end
end
