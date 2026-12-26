defmodule Enigma.SecretSharingTest do
  use ExUnit.Case, async: true

  test "shares and recovers a secret properly" do
    key = Enigma.hash("hello")
    shares = Enigma.hide_secret_in_shares(key, 5, 4)
    assert length(shares) == 5

    # passing 4 shares instead of 5 should be enough to restore key and retrieve message
    assert key == shares |> tl() |> Enigma.recover_secret_from_shares()
  end

  test "fails on not enough shares" do
    key = Enigma.hash("hello")
    shares = Enigma.hide_secret_in_shares(key, 5, 4)
    assert length(shares) == 5

    # 3 shares when you need at least 4
    refute key ==
             shares
             |> tl()
             |> tl()
             |> Enigma.recover_secret_from_shares()
  end

  test "fails on bad share" do
    key = Enigma.hash("hello")
    shares = Enigma.hide_secret_in_shares(key, 5, 4)
    assert length(shares) == 5

    # one of the shares got jumbled in the process, which should skew the key.
    # Its last byte is its number: another share's one would be refused as a duplicate
    [first_share | rest_shares] = shares
    value_size = byte_size(first_share) - 1
    <<_value::binary-size(^value_size), number>> = first_share
    new_shares = [:crypto.strong_rand_bytes(value_size) <> <<number>> | rest_shares]

    refute key == Enigma.recover_secret_from_shares(new_shares)
  end

  test "failed sharing" do
    key = Enigma.hash("hello")

    assert_raise(
      ArgumentError,
      "secret should be a binary",
      fn -> Enigma.hide_secret_in_shares(5, 4, 3) end
    )

    assert_raise(
      ArgumentError,
      "amount should be a number between 1 and 256, bounds not included",
      fn -> Enigma.hide_secret_in_shares(key, 257, 3) end
    )

    assert_raise(
      ArgumentError,
      "amount of shares should be bigger than threshold",
      fn -> Enigma.hide_secret_in_shares(key, 3, 4) end
    )
  end
end
