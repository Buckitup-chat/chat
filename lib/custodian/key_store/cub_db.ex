defmodule Custodian.KeyStore.CubDb do
  @moduledoc """
  The key store of a node in its own process (`pq_recovery_services` § Two
  ways to run): its own CubDB file, in a directory only the node's OS user
  reads. Chat has no handle on it.

  It also keeps the owner the node took its first endorsement from: chat
  cannot name another one later (`Custodian.Owner`).
  """

  @behaviour Custodian.KeyStore

  use Toolbox.OriginLog

  alias Custodian.KeyStore.Key

  @db __MODULE__
  @key :node_key
  @endorsement_key :endorsement
  @owner_key :owner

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
    if CubDB.get(@db, @key) == nil do
      case CubDB.put_new(@db, @key, Key.generate()) do
        :ok -> ["Recovery node key generated: ", id()] |> log(:info)
        {:error, :exists} -> :ok
      end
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

  @doc "The owner the node took its first endorsement from, `nil` before one"
  @spec owner() :: %{user_hash: String.t(), sign_pkey: binary()} | nil
  def owner, do: CubDB.get(@db, @owner_key)

  @doc "Keeps `owner` unless the store has one: the first owner stays"
  @spec pin_owner(%{user_hash: String.t(), sign_pkey: binary()}) :: :ok | {:error, :exists}
  def pin_owner(owner), do: CubDB.put_new(@db, @owner_key, owner)

  defp private_key do
    CubDB.get(@db, @key) || raise "the node has no key, call load_or_create/0 first"
  end
end
