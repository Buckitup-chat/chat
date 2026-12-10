defmodule Chat.Recovery.Eth.Address do
  @moduledoc """
  An Ethereum address in its mixed-case checksum form (EIP-55), which is how
  ethers, and so the TypeScript services, print one.
  """

  alias Chat.Recovery.Eth.Keccak

  @doc "Checksum form of an address in `0x` hex of either case"
  @spec checksum(String.t()) :: String.t()
  def checksum("0x" <> hex) do
    hex = String.downcase(hex)
    digits = hex |> Keccak.hash() |> Base.encode16(case: :lower)

    [hex, digits]
    |> Enum.map(&String.graphemes/1)
    |> Enum.zip_with(fn [char, digit] ->
      if digit >= "8", do: String.upcase(char), else: char
    end)
    |> then(&IO.iodata_to_binary(["0x" | &1]))
  end
end
