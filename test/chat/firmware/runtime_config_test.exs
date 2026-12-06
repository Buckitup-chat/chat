defmodule Chat.Firmware.RuntimeConfigTest do
  use ExUnit.Case, async: false

  alias Chat.Firmware.Keys

  @env_var "BUCKITUP_FW_KEYS"
  @runtime Path.expand("../../../config/runtime.exs", __DIR__)
  @k1 String.duplicate("11", 32)
  @k2 String.duplicate("22", 32)

  setup do
    saved_env = System.get_env(@env_var)
    saved_raw = Application.get_env(:chat, :firmware_keys_raw)

    on_exit(fn ->
      restore_env(saved_env)
      Application.put_env(:chat, :firmware_keys_raw, saved_raw)
    end)
  end

  test "BUCKITUP_FW_KEYS sets firmware keys, Keys sees both ids" do
    System.put_env(@env_var, "#{@k1},#{@k2}")

    apply_runtime_keys(:dev)

    assert Keys.validate!() == :ok
    assert Keys.ids() == [@k1, @k2] |> Enum.map(&(&1 |> Base.decode16!() |> Keys.key_id()))
  end

  test "unset BUCKITUP_FW_KEYS leaves firmware keys untouched" do
    System.delete_env(@env_var)

    assert runtime_keys_raw(:dev) == nil
  end

  test "empty BUCKITUP_FW_KEYS means no keys" do
    System.put_env(@env_var, "")

    apply_runtime_keys(:dev)

    assert Keys.validate!() == :ok
    assert Keys.ids() == []
  end

  test "test env ignores BUCKITUP_FW_KEYS" do
    System.put_env(@env_var, @k1)

    assert runtime_keys_raw(:test) == nil
  end

  test "invalid value fails boot validation without leaking key material" do
    bad = String.duplicate("zz", 32)
    System.put_env(@env_var, "#{@k1},#{bad}")

    apply_runtime_keys(:dev)
    error = assert_raise ArgumentError, &Keys.validate!/0

    assert error.message =~ "entry 2"
    refute error.message =~ bad
    refute error.message =~ @k1
  end

  defp apply_runtime_keys(env),
    do: Application.put_env(:chat, :firmware_keys_raw, runtime_keys_raw(env))

  defp runtime_keys_raw(env) do
    @runtime
    |> Config.Reader.read!(env: env)
    |> get_in([:chat, :firmware_keys_raw])
  end

  defp restore_env(nil), do: System.delete_env(@env_var)
  defp restore_env(value), do: System.put_env(@env_var, value)
end
