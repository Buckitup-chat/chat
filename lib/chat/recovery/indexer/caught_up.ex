defmodule Chat.Recovery.Indexer.CaughtUp do
  @moduledoc """
  When the indexer last had every block up to the chain's head, per database.
  Alerts go out only while that is recent: in an index still catching up, a
  round looks live until its cancellation is read.

  Kept in memory, and `forget/0` at each start of the indexer: what was reached
  before a restart or an offline period says nothing of the blocks since. By
  the monotonic clock, which no client can move.

  Recent is 10 minutes: longer than the indexer's longest back-off (5 min) and
  than all retries of a delivery (7.5 min), so a short RPC failure holds nothing
  back.
  """

  @recent :timer.minutes(10)
  @since {__MODULE__, :since}

  @doc "Drops what was reached so far, in every database"
  @spec forget(integer()) :: :ok
  def forget(at \\ now()), do: :persistent_term.put(@since, at)

  @spec mark(module(), integer()) :: :ok
  def mark(repo, at \\ now()), do: :persistent_term.put({__MODULE__, repo}, at)

  @spec recent?(module()) :: boolean()
  def recent?(repo) do
    case :persistent_term.get({__MODULE__, repo}, nil) do
      nil -> false
      at -> at > :persistent_term.get(@since, at - 1) and now() - at <= @recent
    end
  end

  # Integers only in the terms: replacing one costs no global garbage collection
  defp now, do: System.monotonic_time(:millisecond)
end
