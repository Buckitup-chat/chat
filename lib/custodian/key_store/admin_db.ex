defmodule Custodian.KeyStore.AdminDb do
  @moduledoc "The key store of a node that runs in the chat VM: its key is in AdminDB."

  @behaviour Custodian.KeyStore

  use Toolbox.OriginLog

  alias Chat.AdminDb
  alias Chat.Recovery.Ecies
  alias Curvy.Key

  @key :recovery_node_key
  @endorsement_key :recovery_node_endorsement

  @impl true
  def load_or_create do
    if AdminDb.get(@key) == nil do
      # Of two callers at once the first one's key stays, and only it logs
      case AdminDb.put_new(@key, Curvy.generate_key() |> Key.to_privkey()) do
        :ok -> ["Recovery node key generated: ", id()] |> log(:info)
        {:error, :exists} -> :ok
      end
    end

    :ok
  end

  @impl true
  def public_key do
    private_key()
    |> Key.from_privkey()
    |> Key.to_pubkey(compressed: true)
  end

  @impl true
  def id, do: public_key() |> Custodian.Id.from_pubkey()

  @impl true
  def sign(message) do
    <<_recovery, signature::binary-size(64)>> =
      message
      |> Enigma.Hash.hash()
      |> Curvy.sign(private_key(), hash: :none, normalize: true, compact: true)

    signature
  end

  @impl true
  def decrypt(ciphertext), do: Ecies.decrypt(ciphertext, private_key())

  @impl true
  def endorsement, do: AdminDb.get(@endorsement_key)

  @impl true
  def put_endorsement(%{issued_at: issued_at} = endorsement) do
    AdminDb.get_and_update(@endorsement_key, fn
      %{issued_at: stored_at} = stored when stored_at >= issued_at ->
        {{:error, :not_newer}, stored}

      _older ->
        {:ok, endorsement}
    end)
  end

  defp private_key do
    AdminDb.get(@key) || raise "the node has no key, call load_or_create/0 first"
  end
end
