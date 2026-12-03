defmodule Chat.Firmware.RuntimeConfigTest do
  use ExUnit.Case, async: false

  alias Chat.Firmware.Keys

  @runtime "config/runtime.exs"
  @k1 String.duplicate("11", 32)
  @k2 String.duplicate("22", 32)

  setup do
    on_exit(fn -> System.delete_env("BUCKITUP_FW_KEYS") end)
  end

  test "BUCKITUP_FW_KEYS sets firmware keys, Keys sees both ids" do
    System.put_env("BUCKITUP_FW_KEYS", "#{@k1},#{@k2}")

    raw = runtime_keys_raw(:dev)

    assert raw == "#{@k1},#{@k2}"
    assert raw |> Keys.parse!() |> Enum.map(&Keys.key_id/1) |> length() == 2
  end

  test "unset BUCKITUP_FW_KEYS leaves firmware keys untouched" do
    System.delete_env("BUCKITUP_FW_KEYS")

    assert runtime_keys_raw(:dev) == nil
  end

  test "test env ignores BUCKITUP_FW_KEYS" do
    System.put_env("BUCKITUP_FW_KEYS", @k1)

    assert runtime_keys_raw(:test) == nil
  end

  test "invalid value fails validation without leaking key material" do
    bad = String.duplicate("zz", 32)
    System.put_env("BUCKITUP_FW_KEYS", "#{@k1},#{bad}")

    error = assert_raise ArgumentError, fn -> runtime_keys_raw(:dev) |> Keys.parse!() end

    assert error.message =~ "entry 2"
    refute error.message =~ bad
    refute error.message =~ @k1
  end

  defp runtime_keys_raw(env) do
    @runtime
    |> Config.Reader.read!(env: env)
    |> get_in([:chat, :firmware_keys_raw])
  end
end
