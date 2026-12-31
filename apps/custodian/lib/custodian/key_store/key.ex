defmodule Custodian.KeyStore.Key do
  @moduledoc """
  What a key store does with the node's secp256k1 private key, whichever place
  keeps it (`Custodian.KeyStore`). OpenSSL does all of it: a pure Elixir
  implementation takes a time that depends on the key.
  """

  alias Enigma.Secp256k1
  alias RecoveryCore.Ecies

  @doc "A new private key"
  @spec generate() :: <<_::256>>
  def generate do
    {private_key, _public_key} = Secp256k1.generate_keys()
    private_key
  end

  @doc "The public key of `private_key`, compressed"
  @spec public_key(<<_::256>>) :: <<_::264>>
  def public_key(private_key), do: Secp256k1.private_to_public(private_key)

  @doc "ECDSA over SHA3-256 of `message`: `r‖s` with a low `s`"
  @spec sign(binary(), <<_::256>>) :: <<_::512>>
  def sign(message, private_key) do
    message
    |> Enigma.Hash.hash()
    |> Secp256k1.sign_digest(private_key)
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
