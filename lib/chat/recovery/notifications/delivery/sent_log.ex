defmodule Chat.Recovery.Notifications.Delivery.SentLog do
  @moduledoc """
  The sent-log and its lifecycle: one row per alert and subscription, keyed
  `event_id ":" subscription_id` and unique, so neither a restart nor
  re-indexing repeats an alert marked sent.

  A delivery is claimed (leased 60 s, so another sender of the database leaves
  it alone), then marked sent, or failed and retried after 30 s doubling, 5
  attempts in all. Times are unix seconds; rows live in `Notifications.repo/0`.
  Part of `Chat.Recovery.Notifications.Delivery`.
  """

  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.Delivery.Plan

  @max_attempts 5
  @retry_base 30
  @lease 60

  @primary_key {:key, :string, autogenerate: false}

  schema "recovery_sent_log" do
    field(:subscription_id, :binary_id)
    field(:event_id, :string)
    field(:attempts, :integer, default: 0)
    field(:next_attempt_at, :integer)
    field(:sent_at, :integer)

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @type t :: %__MODULE__{}

  @doc "The key of an alert's delivery to a subscription"
  @spec key(String.t(), String.t()) :: String.t()
  def key(event_id, subscription_id), do: event_id <> ":" <> subscription_id

  @doc "The rows of `keys`, by key"
  @spec by_keys([String.t()]) :: %{String.t() => t()}
  def by_keys(keys) do
    query = from(l in __MODULE__, where: l.key in ^keys)

    query
    |> Notifications.repo().all()
    |> Map.new(&{&1.key, &1})
  end

  @doc "Whether a delivery with this row (`nil`: never tried) is due at `now`"
  @spec due?(t() | nil, integer()) :: boolean()
  def due?(nil, _now), do: true

  def due?(log, now),
    do: is_nil(log.sent_at) and log.attempts < @max_attempts and log.next_attempt_at <= now

  @doc "Leases the delivery for this pass: `true` unless another sender took it first"
  @spec claim(Plan.send(), integer()) :: boolean()
  def claim(send, now) do
    repo = Notifications.repo()

    case send.log do
      nil ->
        row = %{
          key: send.key,
          subscription_id: send.sub.id,
          event_id: send.payload.eventId,
          next_attempt_at: now + @lease,
          inserted_at: DateTime.from_unix!(now)
        }

        __MODULE__
        |> repo.insert_all([row], on_conflict: :nothing, conflict_target: :key)
        |> then(&match?({1, _}, &1))

      _log ->
        query =
          from(l in __MODULE__,
            where: l.key == ^send.key and is_nil(l.sent_at) and l.next_attempt_at <= ^now
          )

        query
        |> repo.update_all(set: [next_attempt_at: now + @lease])
        |> then(&match?({1, _}, &1))
    end
  end

  @doc "When the claimed delivery `key` was first claimed: the same for each of its attempts"
  @spec first_claimed_at(String.t()) :: integer()
  def first_claimed_at(key) do
    query = from(l in __MODULE__, where: l.key == ^key, select: l.inserted_at)

    query
    |> Notifications.repo().one!()
    |> DateTime.to_unix()
  end

  @doc "Marks the delivery sent at `now`"
  @spec mark_sent(Plan.send(), integer()) :: :ok
  def mark_sent(send, now) do
    update(send.key, sent_at: now)
    :ok
  end

  @doc "Counts a failed attempt and schedules the next; returns the attempts so far"
  @spec mark_failed(Plan.send(), integer()) :: pos_integer()
  def mark_failed(send, now) do
    attempts = attempts(send.log) + 1
    update(send.key, attempts: attempts, next_attempt_at: retry_at(attempts, now))

    attempts
  end

  defp attempts(nil), do: 0
  defp attempts(log), do: log.attempts

  defp retry_at(attempts, now), do: now + @retry_base * Integer.pow(2, attempts - 1)

  defp update(key, changes) do
    query = from(l in __MODULE__, where: l.key == ^key)
    Notifications.repo().update_all(query, set: changes)
  end
end
