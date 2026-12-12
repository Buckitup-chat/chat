defmodule Chat.Recovery.Eth.KeccakTest do
  use ExUnit.Case, async: true

  alias Chat.Recovery.Eth.Keccak

  # Bytes 0, 1, 2, … by length, hashed by pycryptodome: every lane differs, in
  # the first block and in the ones after it.
  @counting_vectors %{
    64 => "002030bde3d4cf89919649775cd71875c4d0ab1708a380e03fefc3a28aa24831",
    135 => "cbdfd9dee5faad3818d6b06f95a219fd290b0e1706f6a82e5a595b9ce9faca62",
    136 => "7ce759f1ab7f9ce437719970c26b0a66ff11fe3e38e17df89cf5d29c7d7f807e",
    137 => "ac73d4fae68b8453f764007c1a20ce95994187861f0c3227a3a8e99a73a3b1db",
    272 => "fdf2ec49e749960d3c8521a0219af8d03e30e2b3bf19bd16150ee0eaf133d66e",
    500 => "cbfabf79afab5860388c0abad0004bfbf11a8be32b02427078883c926c25745b"
  }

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

  test "absorbs every lane of every block" do
    for {length, digest} <- @counting_vectors do
      assert {length, hex(Keccak.hash(counting(length)))} == {length, digest}
    end
  end

  test "differs from SHA3-256" do
    refute Keccak.hash("abc") == :crypto.hash(:sha3_256, "abc")
  end

  defp counting(n), do: for(i <- 0..(n - 1), into: <<>>, do: <<i>>)
  defp zeros(n), do: :binary.copy(<<0>>, n)
  defp hex(bytes), do: Base.encode16(bytes, case: :lower)
end
