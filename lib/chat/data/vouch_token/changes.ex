defmodule Chat.Data.VouchToken.Changes do
  @moduledoc """
  Tells processes that vouch tokens were written to the Default unit, by ingest,
  by sync from a peer or by a copy from another unit.

  A subscriber gets `{:vouch_written, subject_hash}`, once the row is committed, or
  `{:vouch_written, :many}` after a copy, which may hold a vouch for anybody.

  A write made while the subscriber was down is not told again: re-check at start
  and from time to time. A switch of the Default unit is told by
  `Chat.Storage.Default`.
  """

  alias Phoenix.PubSub

  @topic "vouch_tokens"
  @copies "vouch_tokens:copies"

  @doc "Every vouch token written"
  @spec subscribe() :: :ok
  def subscribe, do: subscribe_to([@topic, @copies])

  @doc "The vouch tokens written for `subject_hash` only"
  @spec subscribe(String.t()) :: :ok
  def subscribe(subject_hash), do: subscribe_to([subject_topic(subject_hash), @copies])

  @spec announce(String.t()) :: :ok
  def announce(subject_hash),
    do: broadcast([@topic, subject_topic(subject_hash)], {:vouch_written, subject_hash})

  @doc "Tells every subscriber that rows were copied from another unit"
  @spec announce_copy() :: :ok
  def announce_copy, do: broadcast([@copies], {:vouch_written, :many})

  defp subscribe_to(topics), do: Enum.each(topics, &(:ok = PubSub.subscribe(Chat.PubSub, &1)))

  defp broadcast(topics, message),
    do: Enum.each(topics, &PubSub.broadcast(Chat.PubSub, &1, message))

  defp subject_topic(subject_hash), do: "#{@topic}:#{subject_hash}"
end
