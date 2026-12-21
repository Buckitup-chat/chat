defmodule Custodian.KeyStore.Key do
  @moduledoc """
  What a key store does with the node's secp256k1 private key, whichever place
  keeps it (`Custodian.KeyStore`).
  """

  alias Chat.Recovery.Ecies
  alias Curvy.Key

  @doc "A new private key"
  @spec generate() :: <<_::256>>
  def generate, do: Curvy.generate_key() |> Key.to_privkey()

  @doc "The public key of `private_key`, compressed"
  @spec public_key(<<_::256>>) :: <<_::264>>
  def public_key(private_key) do
    private_key
    |> Key.from_privkey()
    |> Key.to_pubkey(compressed: true)
  end

  @doc "ECDSA over SHA3-256 of `message`: `r‖s` with a low `s`"
  @spec sign(binary(), <<_::256>>) :: <<_::512>>
  def sign(message, private_key) do
    <<_recovery, signature::binary-size(64)>> =
      message
      |> Enigma.Hash.hash()
      |> Curvy.sign(private_key, hash: :none, normalize: true, compact: true)

    signature
  end

  @doc "Opens a ciphertext encrypted to the public key of `private_key`"
  @spec decrypt(String.t(), <<_::256>>) :: {:ok, binary()} | {:error, :invalid_ciphertext}
  def decrypt(ciphertext, private_key), do: Ecies.decrypt(ciphertext, private_key)

  @doc "Stores `endorsement` unless `stored` is as new: the `get_and_update` function of a store"
  @spec newer(map(), map() | nil) :: {:ok | {:error, :not_newer}, map()}
  def newer(%{issued_at: issued_at} = endorsement, stored) do
    case stored do
      %{issued_at: stored_at} when stored_at >= issued_at -> {{:error, :not_newer}, stored}
      _older -> {:ok, endorsement}
    end
  end
end
