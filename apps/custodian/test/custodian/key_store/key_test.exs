defmodule Custodian.KeyStore.KeyTest do
  use ExUnit.Case, async: true

  alias Custodian.Descriptor
  alias Custodian.KeyStore.Key
  alias RecoveryCore.Ecies

  @vectors "../../fixtures/node_key_vectors.json"
           |> Path.expand(__DIR__)
           |> File.read!()
           |> Jason.decode!()

  test "generates keys that open what is encrypted to them" do
    key = Key.generate()

    assert <<_::256>> = key
    assert {:ok, "share"} = "share" |> Ecies.encrypt(Key.public_key(key)) |> Key.decrypt(key)
  end

  test "a key with leading zero bytes signs and decrypts" do
    key = <<0::16, 1, :crypto.strong_rand_bytes(29)::binary>>
    public_key = Key.public_key(key)

    assert public_key == curvy_public_key(key)
    assert Descriptor.node_signature?("message", Key.sign("message", key), public_key)
    assert {:ok, "share"} = "share" |> Ecies.encrypt(public_key) |> Key.decrypt(key)
  end

  test "Curvy, which signed for the nodes before, accepts the signatures" do
    for index <- 1..20 do
      key = Key.generate()
      message = "message #{index}"
      digest = Enigma.Hash.hash(message)

      assert message |> Key.sign(key) |> curvy_accepts?(digest, curvy_public_key(key))
    end
  end

  test "the SDK's signatures and the node's own both verify" do
    key = unhex(@vectors["private_key"])
    public_key = unhex(@vectors["public_key"])

    assert public_key == Key.public_key(key)

    for %{"message" => message, "signature" => sdk_signature} <- @vectors["signatures"] do
      assert Descriptor.node_signature?(message, unhex(sdk_signature), public_key)
      assert Descriptor.node_signature?(message, Key.sign(message, key), public_key)
    end
  end

  # Helpers

  defp curvy_public_key(key), do: key |> Curvy.Key.from_privkey() |> Curvy.Key.to_pubkey()

  defp curvy_accepts?(<<r::256, s::256>>, digest, public_key) do
    Curvy.verify(%Curvy.Signature{r: r, s: s}, digest, public_key, hash: :none)
  end

  defp unhex(hex), do: Base.decode16!(hex, case: :lower)
end
