defmodule Chat.Recovery.EciesTest do
  use ExUnit.Case, async: true

  alias Chat.Recovery.Ecies

  @vectors "test/fixtures/recovery/ecies_vectors.json" |> File.read!() |> Jason.decode!()
  @private_key @vectors["private_key"] |> Base.decode16!(case: :lower)
  @public_key @vectors["public_key"] |> Base.decode16!(case: :lower)
  @plaintext @vectors["plaintext"]

  test "round-trips for random keys, compressed or not" do
    for plaintext <- ["", "share", :crypto.strong_rand_bytes(1000)],
        compressed <- [true, false] do
      key = Curvy.generate_key()
      public_key = Curvy.Key.to_pubkey(key, compressed: compressed)

      assert {:ok, ^plaintext} =
               plaintext
               |> Ecies.encrypt(public_key)
               |> Ecies.decrypt(Curvy.Key.to_privkey(key))
    end
  end

  test "encrypts to lowercase hex, with a fresh iv and ephemeral key each time" do
    ciphertext = Ecies.encrypt(@plaintext, @public_key)

    assert ciphertext =~ ~r/\A[0-9a-f]+\z/
    assert <<iv::binary-16, ephemeral::binary-33, _::binary>> = raw(ciphertext)

    assert <<other_iv::binary-16, other_ephemeral::binary-33, _::binary>> =
             @plaintext |> Ecies.encrypt(@public_key) |> raw()

    refute iv == other_iv
    refute ephemeral == other_ephemeral
  end

  describe "SDK vectors" do
    for {name, ciphertext} <- @vectors["from_sdk"] do
      test "decrypts the SDK's #{name}" do
        assert {:ok, @plaintext} = Ecies.decrypt(unquote(ciphertext), @private_key)
      end
    end

    for {name, ciphertext} <- @vectors["from_chat"] do
      test "still decrypts our #{name}, which the SDK decrypted" do
        assert {:ok, @plaintext} = Ecies.decrypt(unquote(ciphertext), @private_key)
      end
    end

    test "the zero_px vectors have a leading zero byte in Px" do
      assert <<0, _::binary-31>> = shared_x(@vectors["from_sdk"]["zero_px"])
      assert <<0, _::binary-31>> = shared_x(@vectors["from_chat"]["zero_px"])
    end

    test "accepts 0x and uppercase hex" do
      ciphertext = @vectors["from_sdk"]["eth_crypto"]

      assert {:ok, @plaintext} = Ecies.decrypt("0x" <> ciphertext, @private_key)
      assert {:ok, @plaintext} = Ecies.decrypt(String.upcase(ciphertext), @private_key)
    end
  end

  describe "refuses" do
    test "a flipped byte in any part" do
      # iv, ephemeral key parity, mac (first and last byte), ciphertext
      for position <- [0, 16, 49, 80, 81] do
        assert {:error, :invalid_ciphertext} =
                 ciphertext() |> flip_byte(position) |> Ecies.decrypt(@private_key)
      end
    end

    test "another private key" do
      assert {:error, :invalid_ciphertext} = Ecies.decrypt(ciphertext(), <<3::256>>)
    end

    test "malformed padding under a valid MAC" do
      assert {:error, :invalid_ciphertext} =
               Ecies.decrypt(@vectors["malformed_padding"], @private_key)
    end

    test "an ephemeral key that is not on the curve" do
      <<iv::binary-16, _::binary-33, rest::binary>> = raw(ciphertext())

      # x = 5 has no point on secp256k1
      assert {:error, :invalid_ciphertext} =
               <<iv::binary, 2, 5::256, rest::binary>>
               |> Base.encode16(case: :lower)
               |> Ecies.decrypt(@private_key)
    end

    test "truncated and non-hex input" do
      for input <- ["", "0x", "zz", binary_part(ciphertext(), 0, 162)] do
        assert {:error, :invalid_ciphertext} = Ecies.decrypt(input, @private_key)
      end
    end

    test "to encrypt to a key that is not on the curve" do
      for key <- [<<2, 5::256>>, <<4, 1::256, 1::256>>, <<5, 1::256>>, "short"] do
        assert_raise MatchError, fn -> Ecies.encrypt(@plaintext, key) end
      end
    end
  end

  defp ciphertext, do: @vectors["from_sdk"]["encrypt_node_release"]

  defp raw(hex), do: Base.decode16!(hex, case: :lower)

  defp shared_x(hex) do
    <<_iv::binary-16, ephemeral::binary-33, _::binary>> = raw(hex)
    Curvy.get_shared_secret(@private_key, ephemeral)
  end

  defp flip_byte(hex, position) do
    <<before::binary-size(^position), byte, rest::binary>> = raw(hex)
    Base.encode16(<<before::binary, Bitwise.bxor(byte, 1), rest::binary>>, case: :lower)
  end
end
