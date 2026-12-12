defmodule Chat.Recovery.Eth.AddressTest do
  use ExUnit.Case, async: true

  alias Chat.Recovery.Eth.Address

  # The examples of EIP-55
  @checksummed [
    "0x52908400098527886E0F7030069857D2E4169EE7",
    "0xde709f2102306220921060314715629080e2fb77",
    "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed",
    "0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359",
    "0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB",
    "0xD1220A0cf47c7B9Be7A2E6BA89F429762e7b9aDb"
  ]

  test "checksums an address of either case" do
    for address <- @checksummed do
      "0x" <> hex = address

      assert address == Address.checksum(String.downcase(address))
      assert address == Address.checksum("0x" <> String.upcase(hex))
    end
  end
end
