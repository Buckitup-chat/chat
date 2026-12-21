defmodule Custodian.Owner do
  @moduledoc """
  Whose endorsement a node takes (`pq_recovery_services` § The owner's
  endorsement).

  In the chat VM that is the device owner, `Chat.Pq.OwnerBootstrap`. A node in
  its own process cannot read chat's records: `RECOVERY_NODE_OWNER` names its
  owner. Chat's proxy posts the owner's `sign_pkey` with the endorsement, and
  the node takes only the key that hashes to that owner. So neither a chat that
  runs foreign code nor another process on the host can name another owner.
  """

  alias Chat.Data.Types.UserHash
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Recovery.Config

  @type t :: %{user_hash: String.t(), sign_pkey: binary()}

  @doc "The owner whose endorsement counts; in the own-process mode with the key `args` posted"
  @spec get(map()) :: t() | nil
  def get(args) do
    if process?(),
      do: with_posted_key(Config.node_owner(), args["owner_sign_pkey"]),
      else: OwnerBootstrap.owner()
  end

  # A user hash is the hash of the card's `sign_pkey` (`Chat.Data.User.extract_pq_card/1`)
  defp with_posted_key(user_hash, posted) do
    with true <- is_binary(posted),
         {:ok, sign_pkey} <- Base.decode64(posted),
         ^user_hash <- sign_pkey |> EnigmaPq.hash() |> UserHash.from_binary() do
      %{user_hash: user_hash, sign_pkey: sign_pkey}
    else
      _ -> nil
    end
  end

  @doc "Whether `user_hash` is the owner whose endorsement counts"
  @spec owner?(String.t()) :: boolean()
  def owner?(user_hash) do
    if process?(),
      do: user_hash == Config.node_owner(),
      else: match?(%{user_hash: ^user_hash}, OwnerBootstrap.owner())
  end

  defp process?, do: Config.node_mode() == :process

  @doc "`args` with chat's owner's key in place of any posted one, for a node in its own process"
  @spec post_key(map()) :: map()
  def post_key(args) do
    sign_pkey =
      case OwnerBootstrap.owner() do
        nil -> nil
        %{sign_pkey: sign_pkey} -> Base.encode64(sign_pkey)
      end

    Map.put(args, "owner_sign_pkey", sign_pkey)
  end
end
