defmodule ChatWebTest.MainLive.Admin.FirmwareErrorTest do
  use ExUnit.Case, async: true

  alias ChatWeb.MainLive.Admin.FirmwareError

  test "decrypt reasons get readable texts" do
    assert FirmwareError.message({:unknown_key, "abcdef"}) ==
             "Upgrade failed: firmware is encrypted with an unknown key (abcdef)"

    assert FirmwareError.message(:unknown_key) =~ "unknown key"
    assert FirmwareError.message(:corrupt) =~ "corrupt"
    assert FirmwareError.message(:truncated) =~ "incomplete"
  end

  test "other reasons are inspected" do
    assert FirmwareError.message(:upgrade_failed) == "Upgrade failed: :upgrade_failed"
  end
end
