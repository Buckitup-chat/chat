defmodule Chat.Recovery.Ecies do
  @moduledoc """
  The recovery SDK's ECIES over secp256k1 (eccrypto, as eth-crypto serializes
  it): the form node protocol v3 carries deposits and releases in.

  A ciphertext is the lowercase hex of
  `iv(16) ‖ ephemeral public key, compressed (33) ‖ mac(32) ‖ ciphertext`.
  `SHA-512(Px)`, where `Px` is the x coordinate of the ECDH point, splits into
  the AES-256-CBC key and the HMAC-SHA-256 key. The MAC covers
  `iv ‖ ephemeral public key, uncompressed (65) ‖ ciphertext`.

  `Px` is always 32 bytes, zero-padded. eccrypto's JavaScript fallback strips
  its leading zeros, so one in 256 of the ciphertexts it makes is refused here.
  """

  alias Curvy.Key
  alias Enigma.Secp256k1

  @p 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F

  @doc """
  Encrypts `plaintext` to `recipient_pubkey`, a raw secp256k1 public key,
  compressed (33 bytes) or uncompressed (65). Raises if it is not a point on
  the curve.
  """
  @spec encrypt(binary(), binary()) :: String.t()
  def encrypt(plaintext, recipient_pubkey) do
    {:ok, recipient} = parse_public_key(recipient_pubkey)
    {ephemeral_private, ephemeral_public} = Secp256k1.generate_keys()
    {:ok, ephemeral} = parse_public_key(ephemeral_public)
    iv = :crypto.strong_rand_bytes(16)
    {cipher_key, mac_key} = derive_keys(ephemeral_private, recipient)

    ciphertext =
      :crypto.crypto_one_time(:aes_256_cbc, cipher_key, iv, plaintext,
        encrypt: true,
        padding: :pkcs_padding
      )

    [
      iv,
      ephemeral_public,
      mac(mac_key, iv, ephemeral, ciphertext),
      ciphertext
    ]
    |> IO.iodata_to_binary()
    |> Base.encode16(case: :lower)
  end

  @doc """
  Decrypts `hex` (with or without `0x`) with the raw 32-byte `private_key`.

  The MAC is checked before anything is decrypted, and every refusal is the
  same error, so the answer does not tell a sender which check failed.
  """
  @spec decrypt(String.t(), <<_::256>>) :: {:ok, binary()} | {:error, :invalid_ciphertext}
  def decrypt(hex, <<_::256>> = private_key) do
    with {:ok, <<iv::binary-16, ephemeral::binary-33, mac::binary-32, ciphertext::binary>>} <-
           decode_hex(hex),
         {:ok, ephemeral} <- parse_public_key(ephemeral),
         {cipher_key, mac_key} = derive_keys(private_key, ephemeral),
         {:mac, true} <- {:mac, :crypto.hash_equals(mac(mac_key, iv, ephemeral, ciphertext), mac)},
         {:ok, plaintext} <- decipher(cipher_key, iv, ciphertext) do
      {:ok, plaintext}
    else
      _ -> {:error, :invalid_ciphertext}
    end
  end

  defp decode_hex("0x" <> hex), do: Base.decode16(hex, case: :mixed)
  defp decode_hex(hex), do: Base.decode16(hex, case: :mixed)

  # The MAC proves only that the sender knew the shared key: the padding may still be malformed.
  defp decipher(key, iv, ciphertext) do
    {:ok,
     :crypto.crypto_one_time(:aes_256_cbc, key, iv, ciphertext,
       encrypt: false,
       padding: :pkcs_padding
     )}
  rescue
    ErlangError -> :error
  end

  # Returns the point uncompressed (65 bytes), as the MAC covers it. Curvy does
  # not check that a point is on the curve; multiplying one that is not by the
  # private key leaks the key modulo small factors (invalid-curve attack).
  defp parse_public_key(<<prefix, _::binary>> = raw)
       when (prefix in [2, 3] and byte_size(raw) == 33) or (prefix == 4 and byte_size(raw) == 65) do
    %Key{point: %{x: x, y: y}} = key = Key.from_pubkey(raw)

    if x < @p and y < @p and rem(y * y - x * x * x - 7, @p) == 0,
      do: {:ok, Key.to_pubkey(key, compressed: false)},
      else: :error
  end

  defp parse_public_key(_), do: :error

  defp derive_keys(private, public) do
    # :crypto (OpenSSL) runs the ECDH in constant time, unlike Curvy
    <<cipher_key::binary-32, mac_key::binary-32>> =
      private
      |> Secp256k1.compute_secret(public)
      |> then(&:crypto.hash(:sha512, &1))

    {cipher_key, mac_key}
  end

  defp mac(mac_key, iv, ephemeral, ciphertext) do
    :crypto.mac(:hmac, :sha256, mac_key, [iv, ephemeral, ciphertext])
  end
end
