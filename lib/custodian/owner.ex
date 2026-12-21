defmodule Custodian.Owner do
  @moduledoc """
  Whose endorsement a node takes (`pq_recovery_services` § The owner's
  endorsement).

  In the chat VM that is the device owner, `Chat.Pq.OwnerBootstrap`. A node in
  its own process cannot read chat's records: chat's proxy posts the owner
  with the endorsement, and the node pins the first owner it accepts an
  endorsement from (`Custodian.KeyStore.CubDb`). After that a posted owner is
  ignored, so a chat that runs foreign code cannot hand the node to another
  operator. Before it the node holds no share, so there is nothing to take.
  """

  alias Chat.Pq.OwnerBootstrap
  alias Chat.Recovery.Config
  alias Custodian.KeyStore

  @type t :: %{user_hash: String.t(), sign_pkey: binary()}

  @doc "The owner whose endorsement counts, from `args` as posted only before a node pinned one"
  @spec get(map()) :: t() | nil
  def get(args \\ %{}) do
    if process?(),
      do: KeyStore.CubDb.owner() || posted(args["owner"]),
      else: OwnerBootstrap.owner()
  end

  @doc "Whether `user_hash` is the owner whose endorsement counts"
  @spec owner?(String.t()) :: boolean()
  def owner?(user_hash) do
    case get() do
      %{user_hash: ^user_hash} -> true
      _ -> false
    end
  end

  @doc "Keeps the owner of an accepted endorsement, in the own-process mode only"
  @spec pin(t()) :: :ok
  def pin(owner) do
    if process?(), do: KeyStore.CubDb.pin_owner(owner)

    :ok
  end

  @doc "The owner as chat's proxy posts it, see `posted/1`"
  @spec to_posted(t() | nil) :: map() | nil
  def to_posted(nil), do: nil

  def to_posted(%{user_hash: user_hash, sign_pkey: sign_pkey}),
    do: %{"user_hash" => user_hash, "sign_pkey" => Base.encode64(sign_pkey)}

  defp posted(%{"user_hash" => user_hash, "sign_pkey" => sign_pkey})
       when is_binary(user_hash) and is_binary(sign_pkey) do
    case Base.decode64(sign_pkey) do
      {:ok, key} -> %{user_hash: user_hash, sign_pkey: key}
      :error -> nil
    end
  end

  defp posted(_), do: nil

  defp process?, do: Config.node_mode() == :process
end
