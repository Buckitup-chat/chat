defmodule Custodian.Test.MemoryKeyStore do
  @moduledoc "A key store that lives as long as its process"

  @behaviour Custodian.KeyStore

  use Agent

  alias Custodian.KeyStore.Key

  def start_link(_opts), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  @doc "The private key, `nil` before `load_or_create/0`"
  def private_key, do: get(:key)

  @doc "Puts `private_key` in place of the node's, as a restored store would"
  def put_key(private_key), do: Agent.update(__MODULE__, &Map.put(&1, :key, private_key))

  def forget_key, do: Agent.update(__MODULE__, &Map.delete(&1, :key))

  @impl true
  def load_or_create,
    do: Agent.update(__MODULE__, &Map.put_new_lazy(&1, :key, fn -> Key.generate() end))

  @impl true
  def public_key, do: private_key() |> Key.public_key()

  @impl true
  def id, do: public_key() |> Custodian.Id.from_pubkey()

  @impl true
  def sign(message), do: Key.sign(message, private_key())

  @impl true
  def decrypt(ciphertext), do: Key.decrypt(ciphertext, private_key())

  @impl true
  def endorsement, do: get(:endorsement)

  @impl true
  def put_endorsement(endorsement) do
    Agent.get_and_update(__MODULE__, fn state ->
      {result, stored} = Key.newer(endorsement, state[:endorsement])
      {result, Map.put(state, :endorsement, stored)}
    end)
  end

  defp get(key), do: Agent.get(__MODULE__, & &1[key])
end
