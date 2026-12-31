defmodule Custodian.Store.NodeKey do
  @moduledoc """
  Finds the shares made for the node's key among those that do not name one,
  for `Custodian.Store`.

  They were stored before a share named its node (store format 1), under this
  key or one the node has lost. Only opening one tells: a share that opens gets
  the node's id. The others stay as they are, never counted nor held, and are
  tried again at the next start, in case the lost key has come back.
  """

  import Ecto.Query

  use Toolbox.OriginLog

  alias Custodian.KeyStore
  alias Custodian.Store.Share

  @doc "Puts the node's id on every unnamed share its key opens"
  @spec label_shares(Ecto.Repo.t()) :: :ok
  def label_shares(repo) do
    node_id = KeyStore.id()

    # The ciphertexts one at a time: a store of large shares would not fit in memory
    from(s in Share, where: s.node_id == "", select: {s.secret_id, s.state, s.depositor})
    |> repo.all()
    |> Enum.reject(&label_if_opened(&1, node_id, repo))
    |> warn_of_unopened()
  end

  defp label_if_opened({secret_id, state, depositor}, node_id, repo) do
    unnamed =
      from(s in Share,
        where: s.secret_id == ^secret_id and s.state == ^state,
        where: s.depositor == ^depositor and s.node_id == ""
      )

    with share_ecies when is_binary(share_ecies) <-
           unnamed |> select([s], s.share_ecies) |> repo.one(),
         {:ok, _share} <- KeyStore.decrypt(share_ecies) do
      unnamed |> repo.update_all(set: [node_id: node_id])
      true
    else
      _ -> false
    end
  end

  defp warn_of_unopened([]), do: :ok

  defp warn_of_unopened(shares) do
    [shares |> length() |> Integer.to_string(), " shares do not open with the node key: not held"]
    |> log(:warning)

    :ok
  end
end
