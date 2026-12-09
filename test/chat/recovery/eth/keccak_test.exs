defmodule Chat.Recovery.Eth.KeccakTest do
  use ExUnit.Case, async: true

  alias Chat.Recovery.Eth.Keccak

  test "matches the known Keccak-256 vectors" do
    assert hex(Keccak.hash("")) ==
             "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"

    assert hex(Keccak.hash("abc")) ==
             "4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45"
  end

  test "pads across the rate boundary as ethers.js does" do
    assert hex(Keccak.hash(zeros(135))) ==
             "29e3704feeca7fb9ba229f0fa04d9b36449cf3ad6e1d85d9cfff3a10df9abc3e"

    assert hex(Keccak.hash(zeros(136))) ==
             "3a5912a7c5faa06ee4fe906253e339467a9ce87d533c65be3c15cb231cdb25f9"
  end

  test "differs from SHA3-256" do
    refute Keccak.hash("abc") == :crypto.hash(:sha3_256, "abc")
  end

  defp zeros(n), do: :binary.copy(<<0>>, n)
  defp hex(bytes), do: Base.encode16(bytes, case: :lower)
end
