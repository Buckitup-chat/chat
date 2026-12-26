defmodule RecoveryCore.Eth.RevertTest do
  use ExUnit.Case, async: true

  alias RecoveryCore.Eth.Revert

  # The selector of SecretDoesNotExist()
  @selector "0x9a117e98"

  test "the contract's unknown secret is :not_found, in any form the RPC sends it" do
    for data <- [@selector, "0x9A117E98"] do
      assert :not_found = Revert.classify(3, "execution reverted", data)
      assert :not_found = Revert.classify(-32_015, "VM error", "Reverted " <> data)
    end
  end

  test "any other revert is a :bad_answer" do
    assert :bad_answer = Revert.classify(3, "", nil)
    assert :bad_answer = Revert.classify(-32_000, "", "0xdeadbeef")
    assert :bad_answer = Revert.classify(-32_000, "execution reverted", "0x")
    assert :bad_answer = Revert.classify(-32_015, "VM execution error.", nil)
  end

  test "an error of the RPC node itself is :unreachable" do
    assert :unreachable = Revert.classify(-32_005, "rate limited", nil)
    assert :unreachable = Revert.classify(-32_005, "rate limited", %{"see" => "docs"})
  end
end
