defmodule Custodian.HostTest do
  use Custodian.Test.DataCase, async: false

  alias Custodian.Host

  test "a missing or an unknown option fails the boot" do
    assert_raise ArgumentError, ~r/key_store.*owner_key/, fn ->
      Host.setup(repo: fn -> Repo end, deployment: fn -> nil end)
    end

    assert_raise ArgumentError, ~r/unknown keys \[:rpo\]/, fn -> Host.setup(rpo: 1) end
  end

  test "by default the time is the system's and the host is online" do
    assert_in_delta Host.now_unix(), System.os_time(:second), 1
    assert Host.online?()
  end
end
