defmodule Enigma.Secp256k1Test do
  use ExUnit.Case, async: true

  alias Enigma.Secp256k1

  @half_order div(0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141, 2)

  # Vectors made with Curvy 0.3.1, which produced the keys and signatures already stored
  @alice_private Base.decode16!(
                   "2bd806c97f0e00af1a1fc3328fa763a9269723c8db8fac4f93af71db186d6e90",
                   case: :lower
                 )
  @alice_public Base.decode16!(
                  "039997a497d964fc1a62885b05a51166a65a90df00492c8d7cf61d6accf54803be",
                  case: :lower
                )
  @bob_private Base.decode16!(
                 "81b637d8fcd2c6da6359e6963113a1170de795e4b725b84d1e0b4cfd9ec58ce9",
                 case: :lower
               )
  @bob_public Base.decode16!(
                "024edfcf9dfe6c0b5c83d1ab3f78d1b39a46ebac6798e08e19761f5ed89ec83c10",
                case: :lower
              )
  @message "Hi there"
  @signature "19eb2622a51f50aace745b2c9f44458bd2c8b49f482c8454b0c637bf3727a905" <>
               "3a776d64f3957f56111ae18511bab2c64c458fce383b87f86a0e3273d1e73660"

  describe "Curvy compatibility" do
    test "derives the same public keys" do
      assert Enigma.private_to_public(@alice_private) == @alice_public
      assert Enigma.private_to_public(@bob_private) == @bob_public
    end

    test "computes the same secret from both sides" do
      secret = hex("05aaea3882116920f603246a563cc2f3da5704bdf9d33ca60a29298956c26cf9")

      assert Enigma.compute_secret(@alice_private, @bob_public) == secret
      assert Enigma.compute_secret(@bob_private, @alice_public) == secret
    end

    test "keeps the leading zero byte of a secret" do
      public = hex("0354b9363b996f3723155195da8c84e2eaca3ec211524e7f97939d4b86659e47fa")
      secret = hex("00ca79fc19c552cd05b97b65903ebf1301f543bf190f927e7e08b79dc4ca7f15")

      assert Enigma.compute_secret(@alice_private, public) == secret
    end

    test "accepts a compact signature" do
      assert Enigma.valid_sign?(hex(@signature), @message, @alice_public)
    end

    test "accepts a compact signature with a leading zero byte" do
      signature =
        hex(
          "002b71c29b3c7e479377c12d5d9c8119012f181a4b69826951154fcd44c1999d" <>
            "38ae878eea46370fa7acef9fc4aaab1c325b54343ca82b9c023cfe3e351f2325"
        )

      assert Enigma.valid_sign?(signature, "message 116", @alice_public)
    end

    test "accepts a compact signature with a recovery prefix" do
      assert Enigma.valid_sign?(<<31, hex(@signature)::binary>>, @message, @alice_public)
    end

    test "accepts a DER signature" do
      signature =
        hex(
          "3044022019eb2622a51f50aace745b2c9f44458bd2c8b49f482c8454b0c637bf3727a905" <>
            "02203a776d64f3957f56111ae18511bab2c64c458fce383b87f86a0e3273d1e73660"
        )

      assert Enigma.valid_sign?(signature, @message, @alice_public)
    end
  end

  describe "sign" do
    test "produces valid 64 byte signatures with low S" do
      # raw :crypto signatures have high S half of the time
      for index <- 1..100 do
        message = "message #{index}"
        signature = Enigma.sign(message, @alice_private)

        assert <<_r::binary-size(32), s::unsigned-size(256)>> = signature
        assert s <= @half_order
        assert Enigma.valid_sign?(signature, message, @alice_public)
      end
    end
  end

  describe "sign_digest" do
    test "signs the digest itself, not a hash of it" do
      signature = @message |> sha256() |> Secp256k1.sign_digest(@alice_private)

      assert Enigma.valid_sign?(signature, @message, @alice_public)
    end

    test "produces valid 64 byte signatures with low S for any key" do
      for index <- 1..200 do
        {private, public} = Enigma.generate_keys()
        message = "message #{index}"
        signature = message |> sha256() |> Secp256k1.sign_digest(private)

        assert <<_r::binary-size(32), s::unsigned-size(256)>> = signature
        assert s <= @half_order
        assert Enigma.valid_sign?(signature, message, public)
      end
    end

    test "keeps the leading zero byte of r and of s" do
      digest = sha256(@message)
      signatures = Stream.repeatedly(fn -> Secp256k1.sign_digest(digest, @alice_private) end)

      zero_r = Enum.find(signatures, &match?(<<0, _::binary-size(63)>>, &1))
      zero_s = Enum.find(signatures, &match?(<<_r::binary-size(32), 0, _::binary-size(31)>>, &1))

      assert Enigma.valid_sign?(zero_r, @message, @alice_public)
      assert Enigma.valid_sign?(zero_s, @message, @alice_public)
    end

    defp sha256(message), do: :crypto.hash(:sha256, message)
  end

  describe "valid_sign? rejects" do
    test "an all-zero signature" do
      refute Enigma.valid_sign?(<<0::512>>, @message, @alice_public)
      refute Enigma.valid_sign?(<<31, 0::512>>, @message, @alice_public)
      refute Enigma.valid_sign?(<<0x30, 6, 2, 1, 0, 2, 1, 0>>, @message, @alice_public)
    end

    test "another message or signer" do
      refute Enigma.valid_sign?(hex(@signature), "Hi there!", @alice_public)
      refute Enigma.valid_sign?(hex(@signature), @message, @bob_public)
    end

    test "a malformed signature" do
      refute Enigma.valid_sign?("junk", @message, @alice_public)
      refute Enigma.valid_sign?("", @message, @alice_public)
    end

    test "a malformed or off-curve public key" do
      refute Enigma.valid_sign?(hex(@signature), @message, "junk")
      refute Enigma.valid_sign?(hex(@signature), @message, <<2, 5::256>>)
    end
  end

  test "generates a matching key pair" do
    {private, public} = Enigma.generate_keys()

    assert byte_size(private) == 32
    assert byte_size(public) == 33
    assert Enigma.private_to_public(private) == public
  end

  defp hex(string), do: Base.decode16!(string, case: :lower)
end
