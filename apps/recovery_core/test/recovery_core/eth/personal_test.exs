defmodule RecoveryCore.Eth.PersonalTest do
  use ExUnit.Case, async: true

  alias Enigma.Secp256k1
  alias RecoveryCore.Eth.Personal

  # Made by ethers.js v6 `Wallet.signMessage` with a throwaway key.
  @address "0x2c7536e3605d9c16a7a3d7b1898e529396a65c23"
  @public_key "044e3b81af9c2234cad09d679ce6035ed1392347ce64ce405f5dcd36228a25de6e47fd35c4215d1edf53e6f83de344615ce719bdb0fd878f6ed76f06dd277956de"
  @message "buckitup/recovery-node/v1\nrelease\n0xabc"
  @signature "0xde793e9fefd2052222aceeeb41a79375f66fa71262d83464fec9465c77fc5a254e474996d00566b568af86ad4ccb79f491c25daf61617684ed49d95dd01030721b"

  test "hashes as ethers.hashMessage" do
    assert Personal.hash("hello") |> Base.encode16(case: :lower) ==
             "50b2c43fd39106bafbba0da34fc430e1f91e3c96ea2acee2bc34119f92b37750"
  end

  test "recovers the ethers.js signer's address and public key" do
    assert {:ok, @address} = Personal.recover_address(@message, @signature)
    assert {:ok, public_key} = Personal.recover_public_key(@message, @signature)
    assert Base.encode16(public_key, case: :lower) == @public_key
  end

  test "accepts a raw signature and v as 0/1" do
    <<rs::binary-64, v>> = raw_signature()

    assert {:ok, @address} = Personal.recover_address(@message, <<rs::binary, v - 27>>)
  end

  test "recovers the signer of an OpenSSL signature by one of the two v" do
    {private, public} = Secp256k1.generate_keys()
    signature = @message |> Personal.hash() |> Secp256k1.sign_digest(private)

    signers =
      for v <- [27, 28],
          {:ok, signer} <- [Personal.recover_public_key(@message, <<signature::binary, v>>)],
          do: compress(signer)

    assert public in signers
  end

  defp compress(<<4, x::binary-size(32), y::256>>), do: <<2 + rem(y, 2), x::binary>>

  test "another message recovers another address" do
    assert {:ok, address} = Personal.recover_address("tampered", @signature)
    refute address == @address
  end

  test "rejects malformed signatures" do
    <<rs::binary-64, _v>> = raw_signature()

    assert {:error, :invalid_signature} = Personal.recover_address(@message, <<rs::binary, 29>>)
    assert {:error, :invalid_signature} = Personal.recover_address(@message, <<0::520>>)
    assert {:error, :invalid_signature} = Personal.recover_address(@message, "0xzz")
  end

  test "rejects a signature whose r is not the x of a point on the curve" do
    for v <- [27, 28] do
      assert {:error, :invalid_signature} =
               Personal.recover_address(@message, <<5::256, 1::256, v>>)
    end
  end

  defp raw_signature, do: @signature |> String.trim_leading("0x") |> Base.decode16!(case: :lower)
end
