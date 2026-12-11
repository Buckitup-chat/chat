defmodule Enigma.Crypt do
  @moduledoc """
  Crtypting functions
  """

  alias Enigma.Cipher
  alias Enigma.Secp256k1

  defdelegate generate_keys, to: Secp256k1
  defdelegate compute_secret(private, public), to: Secp256k1
  defdelegate private_to_public(private), to: Secp256k1

  def generate_secret do
    :crypto.strong_rand_bytes(32)
  end

  def encrypt(data, private, public) do
    secret = compute_secret(private, public)

    data
    |> Cipher.cipher(secret)
  end

  def encrypt_and_sign(data, private, public) do
    {
      encrypt(data, private, public),
      sign(data, private)
    }
  end

  def encrypt_and_bisign(data, src_private, dst_private) do
    dst_public = private_to_public(dst_private)
    {encrypted_data, data_sign} = encrypt_and_sign(data, src_private, dst_public)
    encrypted_data_sign = sign(encrypted_data, dst_private)

    {encrypted_data, data_sign, encrypted_data_sign}
  end

  def decrypt(encrypted_data, private, public) do
    secret = compute_secret(private, public)

    encrypted_data
    |> Cipher.decipher(secret)
  end

  def decrypt_signed({encrypted_data, sign}, private, public, author_public) do
    decrypted = encrypted_data |> decrypt(private, public)

    if valid_sign?(sign, decrypted, author_public),
      do: {:ok, decrypted},
      else: :error
  end

  def decrypt_bisigned({encrypted_data, data_sign, encrypted_data_sign}, private, author_public) do
    public = private_to_public(private)

    if valid_sign?(encrypted_data_sign, encrypted_data, public),
      do: decrypt_signed({encrypted_data, data_sign}, private, author_public, author_public),
      else: :error_out_sign
  end

  defdelegate sign(data, private), to: Secp256k1
  defdelegate valid_sign?(sign, data, public), to: Secp256k1
end
