defmodule Custodian.Store.Nonces do
  @moduledoc """
  The nonces of the requests a custodian node accepted, for `Custodian.Store`:
  each is spent once, while its `ts` is in the window.

  The store keeps the highest cutoff it swept below, so a `ts` under it is
  `:stale`, also after a restart with an earlier clock.
  """

  import Ecto.Query

  alias Chat.TimeKeeper
  alias Custodian.Store.Nonce

  # How long a signed request stays valid, as in the TypeScript node
  @window 300

  # How far ahead of this node's clock a request's `ts` may be
  @skew 30

  @doc "How far ahead of this node's clock a request's `ts` may be, in seconds"
  @spec skew() :: non_neg_integer()
  def skew, do: @skew

  @doc """
  Spends `nonce` of a request signed at `ts` on `repo`. Inside a transaction,
  a rollback gives it back.
  """
  @spec spend(String.t(), integer(), Ecto.Repo.t()) :: :ok | {:error, :stale | :future | :used}
  def spend(nonce, ts, repo) do
    # Checked again after the insert: if `ts` left the window in between, the
    # nonce may have been swept, and this would be its replay.
    with :ok <- check_window(ts, repo),
         :ok <- insert(nonce, ts, repo) do
      check_window(ts, repo)
    end
  end

  @doc "Whether a request signed at `ts` is in the window"
  @spec check_window(integer(), Ecto.Repo.t()) :: :ok | {:error, :stale | :future}
  def check_window(ts, repo) do
    age = TimeKeeper.now_unix() - ts

    cond do
      age < -@skew -> {:error, :future}
      age > @window -> {:error, :stale}
      ts < swept_before(repo) -> {:error, :stale}
      true -> :ok
    end
  end

  @doc "Gives back a spent nonce; one already swept stays gone"
  @spec release(String.t(), integer(), Ecto.Repo.t()) :: :ok
  def release(nonce, ts, repo) do
    from(n in Nonce, where: n.nonce == ^nonce and n.ts == ^ts) |> repo.delete_all()

    :ok
  end

  @doc "Drops the nonces whose `ts` left the window. The cutoff rises with it."
  @spec sweep(Ecto.Repo.t()) :: :ok
  def sweep(repo) do
    oldest = TimeKeeper.now_unix() - @window

    {:ok, :ok} =
      repo.transaction(fn ->
        from(n in Nonce, where: n.ts < ^oldest) |> repo.delete_all()

        repo.query!(
          "UPDATE recovery_node_meta SET swept_before = GREATEST(swept_before, $1)",
          [oldest]
        )

        :ok
      end)

    :ok
  end

  defp swept_before(repo),
    do: from(m in "recovery_node_meta", select: m.swept_before) |> repo.one()

  defp insert(nonce, ts, repo) do
    case repo.insert_all(Nonce, [%{nonce: nonce, ts: ts}], on_conflict: :nothing) do
      {1, _} -> :ok
      {0, _} -> {:error, :used}
    end
  end
end
