defmodule Enigma.Secp256k1 do
  @moduledoc """
  secp256k1 keys, ECDH and ECDSA on top of `:crypto`, constant time in the
  private key.

  Public keys are 33 byte compressed points, signatures are 64 byte `r || s`
  with low S, as `@noble/secp256k1` on the frontend requires.
  """

  @curve :secp256k1
  @order 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
  @half_order div(@order, 2)

  @doc "The order of the curve's group (`n`): the bound of private keys and of `r` and `s`."
  @spec order() :: pos_integer()
  def order, do: @order

  def generate_keys do
    {public, private} = :crypto.generate_key(:ecdh, @curve)
    {private, compress(public)}
  end

  def private_to_public(<<private::binary-size(32)>>) do
    {public, _private} = :crypto.generate_key(:ecdh, @curve, private)
    compress(public)
  end

  def compute_secret(private, public), do: :crypto.compute_key(:ecdh, public, private, @curve)

  def sign(data, private) do
    :crypto.sign(:ecdsa, :sha256, data, [private, @curve])
    |> der_to_compact()
  end

  @doc "Signs a 32 byte `digest` as it is, whichever hash made it. Two signatures of one digest differ."
  @spec sign_digest(<<_::256>>, <<_::256>>) :: <<_::512>>
  def sign_digest(<<_::256>> = digest, private) do
    # `:sha256` only names the digest's size: nothing is hashed
    :crypto.sign(:ecdsa, :sha256, {:digest, digest}, [private, @curve])
    |> der_to_compact()
  end

  @doc "Accepts compact (64 bytes, or 65 with a recovery prefix) and DER signatures."
  def valid_sign?(sign, data, public) do
    :crypto.verify(:ecdsa, :sha256, data, to_der(sign), [public, @curve])
  rescue
    # :crypto raises on a public key that is malformed or not on the curve
    ErlangError -> false
  end

  defp compress(<<4, x::binary-size(32), y::unsigned-size(256)>>),
    do: <<2 + rem(y, 2), x::binary>>

  defp der_to_compact(der) do
    {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der)
    <<r::unsigned-size(256), low_s(s)::unsigned-size(256)>>
  end

  defp low_s(s) when s > @half_order, do: @order - s
  defp low_s(s), do: s

  defp to_der(sign) do
    case sign do
      <<r::unsigned-size(256), s::unsigned-size(256)>> -> compact_to_der(r, s)
      <<_recovery, r::unsigned-size(256), s::unsigned-size(256)>> -> compact_to_der(r, s)
      der -> der
    end
  end

  defp compact_to_der(r, s),
    do: :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})
end
