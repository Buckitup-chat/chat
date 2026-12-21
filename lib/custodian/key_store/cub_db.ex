defmodule Custodian.KeyStore.CubDb do
  @moduledoc """
  The key store of a node in its own process (`pq_recovery_services` § Two
  ways to run): its own CubDB file, in a directory only the node's OS user
  reads. Chat has no handle on it.

  It makes no key while the node's tables hold shares. Those were made for
  another key, of a node that ran in the chat VM or whose directory is lost: a
  new key could not open one, and the node would look healthy.
  """

  @behaviour Custodian.KeyStore

  use Toolbox.OriginLog

  alias Custodian.KeyStore.Key
  alias Custodian.Request
  alias Custodian.Store

  @db __MODULE__
  @key :node_key
  @endorsement_key :endorsement

  @doc "Opens the store in `data_dir`, made readable by this OS user only"
  def child_spec(opts) do
    data_dir = Keyword.fetch!(opts, :data_dir)

    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [data_dir]},
      type: :worker
    }
  end

  def start_link(data_dir) do
    File.mkdir_p!(data_dir)
    File.chmod!(data_dir, 0o700)

    CubDB.start_link(data_dir: data_dir, name: @db, auto_file_sync: true)
  end

  @impl true
  def load_or_create do
    if CubDB.get(@db, @key), do: :ok, else: create()
  end

  defp create do
    case Request.with_store(&Store.any_share?/0) do
      false ->
        put_new_key()

      true ->
        "no node key made: the store holds shares made for another key, is RECOVERY_NODE_DIR lost?"
        |> log(:error)

        {:error, :store_unusable}

      {:error, :not_running, reason} ->
        {:error, reason}
    end
  end

  defp put_new_key do
    case CubDB.put_new(@db, @key, Key.generate()) do
      :ok -> ["Recovery node key generated: ", id()] |> log(:info)
      {:error, :exists} -> :ok
    end

    :ok
  end

  @impl true
  def public_key, do: private_key() |> Key.public_key()

  @impl true
  def id, do: public_key() |> Custodian.Id.from_pubkey()

  @impl true
  def sign(message), do: Key.sign(message, private_key())

  @impl true
  def decrypt(ciphertext), do: Key.decrypt(ciphertext, private_key())

  @impl true
  def endorsement, do: CubDB.get(@db, @endorsement_key)

  @impl true
  def put_endorsement(endorsement),
    do: CubDB.get_and_update(@db, @endorsement_key, &Key.newer(endorsement, &1))

  defp private_key do
    CubDB.get(@db, @key) || raise "the node has no key, call load_or_create/0 first"
  end
end
