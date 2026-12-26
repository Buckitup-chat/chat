defmodule Custodian.Owner do
  @moduledoc """
  Whose endorsement a node takes (`pq_recovery_services` § The owner's
  endorsement): the one the host names, `owner:` of `Custodian.Host`.

  A host apart from chat cannot read the owner's card and names only the
  `user_hash`. The key then comes with the endorsement, as `owner_sign_pkey`,
  and counts only if it hashes to that owner. So neither a chat that runs
  foreign code nor another process on the host can name another owner.
  """

  alias Custodian.Host

  @doc "Whether `user_hash` is the owner whose endorsement counts"
  @spec owner?(String.t()) :: boolean()
  def owner?(user_hash), do: match?(%{user_hash: ^user_hash}, Host.owner())

  @doc "The public signing key of the owner `user_hash`, `nil` when that is not the owner or the key is not known"
  @spec sign_pkey(String.t(), term()) :: binary() | nil
  def sign_pkey(user_hash, posted) do
    case Host.owner() do
      %{user_hash: ^user_hash, sign_pkey: sign_pkey} -> sign_pkey
      %{user_hash: ^user_hash} -> posted_key(user_hash, posted)
      _ -> nil
    end
  end

  # A user hash is the hash of the card's `sign_pkey`
  defp posted_key("u_" <> hash, posted) do
    with true <- is_binary(posted),
         {:ok, sign_pkey} <- Base.decode64(posted),
         ^hash <- sign_pkey |> EnigmaPq.hash() |> Base.encode16(case: :lower) do
      sign_pkey
    else
      _ -> nil
    end
  end
end
