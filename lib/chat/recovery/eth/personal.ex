defmodule Chat.Recovery.Eth.Personal do
  @moduledoc """
  EIP-191 personal messages (`personal_sign`, ethers' `signMessage`): the
  digest, and the signer's public key and address recovered from an `r‖s‖v`
  signature.
  """

  alias Chat.Recovery.Eth.Abi.Codec
  alias Chat.Recovery.Eth.Keccak

  @p 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F
  @n 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141

  @doc "The EIP-191 digest of `message`: Keccak-256 of the prefixed message."
  @spec hash(binary()) :: <<_::256>>
  def hash(message) do
    "\x19Ethereum Signed Message:\n#{byte_size(message)}"
    |> Kernel.<>(message)
    |> Keccak.hash()
  end

  @doc """
  The uncompressed public key (65 bytes, `0x04` prefix) that signed `message`.
  `signature` is 65 bytes `r‖s‖v` (`v` 27/28 or 0/1), raw or as `0x` hex.
  """
  @spec recover_public_key(binary(), binary()) :: {:ok, <<_::520>>} | {:error, :invalid_signature}
  def recover_public_key(message, signature) do
    with {:ok, r, s, recid} <- parse_signature(signature),
         %Curvy.Key{} = key <- recover(r, s, recid, hash(message)),
         true <- on_curve?(key) do
      {:ok, Curvy.Key.to_pubkey(key, compressed: false)}
    else
      _ -> {:error, :invalid_signature}
    end
  end

  @doc "The address (lowercase `0x` hex) that signed `message`."
  @spec recover_address(binary(), binary()) :: {:ok, String.t()} | {:error, :invalid_signature}
  def recover_address(message, signature) do
    with {:ok, public_key} <- recover_public_key(message, signature) do
      {:ok, address(public_key)}
    end
  end

  @doc "The address (lowercase `0x` hex) of an uncompressed secp256k1 public key."
  @spec address(<<_::520>>) :: String.t()
  def address(<<4, xy::binary-size(64)>>) do
    xy
    |> Keccak.hash()
    |> binary_part(12, 20)
    |> Codec.hex()
  end

  defp parse_signature("0x" <> hex) when byte_size(hex) == 130 do
    case Base.decode16(hex, case: :mixed) do
      {:ok, raw} -> parse_signature(raw)
      :error -> :error
    end
  end

  defp parse_signature(<<r::256, s::256, v>>)
       when r in 1..(@n - 1)//1 and s in 1..(@n - 1)//1 and v in [0, 1, 27, 28],
       do: {:ok, r, s, rem(v, 27)}

  defp parse_signature(_), do: :error

  defp recover(r, s, recid, digest) do
    %Curvy.Signature{r: r, s: s, recid: recid}
    |> Curvy.recover_key(digest, hash: :none, compressed: false)
  rescue
    _ -> :error
  end

  # Curvy does not check that a point with x = `r` exists; when none does, it
  # recovers a key that is not on the curve either.
  defp on_curve?(%Curvy.Key{point: %{x: x, y: y}}), do: rem(y * y - x * x * x - 7, @p) == 0
end
