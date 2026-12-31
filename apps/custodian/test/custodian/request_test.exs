defmodule Custodian.RequestTest do
  use ExUnit.Case, async: true

  alias Custodian.Request

  @sig "0x" <> String.duplicate("11", 65)

  describe "nonce_and_sig?" do
    test "takes what clients send: a UUID or random hex, up to 128 bytes" do
      for nonce <- ["0b9c4c0e-7f0e-4c3e-9a55-0a4c5a6d7e8f", "0x" <> String.duplicate("ab", 63)] do
        assert Request.nonce_and_sig?(nonce, @sig)
      end
    end

    test "counts bytes, not graphemes, and refuses a NUL" do
      one_grapheme = "n" <> String.duplicate("\u0301", 64)
      assert String.length(one_grapheme) == 1

      for nonce <- [one_grapheme, String.duplicate("n", 129), "n" <> <<0>>, "", nil, 1] do
        refute Request.nonce_and_sig?(nonce, @sig)
      end
    end

    test "refuses a signature longer than one can be" do
      for sig <- [@sig <> "0", "", nil], do: refute(Request.nonce_and_sig?("n", sig))
    end
  end

  test "parse_ts takes a number or its digits, within what the store keeps" do
    assert {:ok, 1_700_000_000} == Request.parse_ts(1_700_000_000)
    assert {:ok, 1_700_000_000} == Request.parse_ts("1700000000")

    for ts <- [
          2 ** 63,
          "9223372036854775808",
          String.duplicate("1", 20),
          "-1",
          "1x",
          -1,
          1.5,
          nil
        ],
        do: assert(:error == Request.parse_ts(ts))
  end
end
