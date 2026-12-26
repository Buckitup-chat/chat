defmodule Chat.Recovery.Node.KeyStore do
  @moduledoc "The key store of a custodian node that runs in the chat VM: its key is in AdminDB."

  @behaviour Custodian.KeyStore

  use Toolbox.OriginLog

  alias Chat.AdminDb
  alias Custodian.KeyStore.Key

  @key :recovery_node_key
  @endorsement_key :recovery_node_endorsement

  @impl true
  def load_or_create do
    if AdminDb.get(@key) == nil do
      # Of two callers at once the first one's key stays, and only it logs
      case AdminDb.put_new(@key, Key.generate()) do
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
  def endorsement, do: AdminDb.get(@endorsement_key)

  @impl true
  def put_endorsement(endorsement),
    do: AdminDb.get_and_update(@endorsement_key, &Key.newer(endorsement, &1))

  defp private_key do
    AdminDb.get(@key) || raise "the node has no key, call load_or_create/0 first"
  end
end
