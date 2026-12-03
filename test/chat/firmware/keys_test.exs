defmodule Chat.Firmware.KeysTest do
  use ExUnit.Case, async: false
  import Support.Rewire

  alias Chat.Firmware.Keys

  @key_a "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
  @key_b String.duplicate("ff", 32)
  @bad "zz" <> String.duplicate("00", 31)

  defmodule SameIdMock do
    def of(_raw_key), do: "abcdef"
  end

  setup do
    original = Application.get_env(:chat, :firmware_keys_raw)
    on_exit(fn -> Application.put_env(:chat, :firmware_keys_raw, original) end)
  end

  describe "parse!/1" do
    test "decodes single and multiple keys, trimming whitespace" do
      assert [<<0, 1, _::binary-30>>] = Keys.parse!(@key_a)
      assert [_, <<255, _::binary-31>>] = Keys.parse!(" #{@key_a} ,\n#{String.upcase(@key_b)} ")
    end

    test "empty or missing value is no keys" do
      assert [] == Keys.parse!(nil)
      assert [] == Keys.parse!("")
      assert [] == Keys.parse!("  \n")
    end

    test "invalid entry raises naming its position, not the key" do
      for {raw, position} <- [{"#{@key_a},#{@bad}", 2}, {"abc", 1}, {"#{@key_a},,#{@key_b}", 2}] do
        error = assert_raise ArgumentError, fn -> Keys.parse!(raw) end
        assert error.message =~ "entry #{position}"
        refute error.message =~ "zz"
        refute error.message =~ "abc"
      end
    end
  end

  test "key_id/1 matches the test vector" do
    assert "630dcd" == @key_a |> Base.decode16!(case: :lower) |> Keys.key_id()
  end

  test "all/0, ids/0 and known?/1 follow runtime config" do
    Application.put_env(:chat, :firmware_keys_raw, @key_a)
    assert ["630dcd"] == Keys.ids()
    refute Keys.known?("af9613")

    Application.put_env(:chat, :firmware_keys_raw, "#{@key_a},#{@key_b}")
    assert 2 == length(Keys.all())
    assert ["630dcd", "af9613"] == Keys.ids()
    assert Keys.known?("af9613")
  end

  test "validate!/0 passes on valid keys and fails on malformed ones" do
    Application.put_env(:chat, :firmware_keys_raw, "#{@key_a},#{@key_b}")
    assert :ok == Keys.validate!()

    Application.put_env(:chat, :firmware_keys_raw, @bad)
    assert_raise ArgumentError, ~r/entry 1 is not a 64-char hex key/, &Keys.validate!/0
  end

  test "validate!/0 rejects duplicate key ids naming the id and entries" do
    Application.put_env(:chat, :firmware_keys_raw, "#{@key_a},#{@key_b}")
    keys = rewire(Keys, [{Chat.Firmware.KeyId, SameIdMock}])

    error = assert_raise ArgumentError, &keys.validate!/0
    assert error.message =~ "duplicate key id abcdef at entries 1, 2"
    refute error.message =~ @key_a
  end

  test "app start fails on invalid config" do
    Application.put_env(:chat, :firmware_keys_raw, @bad)

    assert_raise ArgumentError, ~r/firmware keys/, fn ->
      Chat.Application.start(:normal, [])
    end
  end
end
