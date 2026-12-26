defmodule Custodian.Holdings do
  @moduledoc """
  The share the node holds for a secret, as a holding check and a release see
  it (`pq_recovery_services` § Endpoints, messages and gates).

  A promoted share is a holding; a staged claim is not. Claims staged before
  the secret reached the chain are settled here once the chain names its
  owner, so a release can serve the owner's claim as soon as the secret has
  landed, as the TypeScript node does.
  """

  alias Custodian.Chain
  alias Custodian.Store
  alias Custodian.Store.Share

  @doc """
  The share held for `secret_id`, or `nil`. Asks the chain only while claims
  are staged for it.
  """
  @spec held(String.t(), keyword()) :: {:ok, Share.t() | nil} | Chain.error()
  def held(secret_id, rpc_opts) do
    case Store.holding(secret_id) do
      %Share{} = share -> {:ok, share}
      nil -> if Store.claims?(secret_id), do: settle(secret_id, rpc_opts), else: {:ok, nil}
    end
  end

  # Read again after the promotion: a concurrent one may have won it
  defp settle(secret_id, rpc_opts) do
    with {:ok, "" <> owner} <- Chain.owner(secret_id, rpc_opts) do
      Store.promote(secret_id, owner)
      {:ok, Store.holding(secret_id)}
    end
  end
end
