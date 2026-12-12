defmodule Chat.Recovery.Eth.AbiTest do
  use ExUnit.Case, async: true

  alias Chat.Recovery.Eth.Abi
  alias Chat.Recovery.Eth.Abi.Codec
  alias Chat.Recovery.Eth.Event

  # One log per event kind, recorded from the OP Mainnet test deployment, with
  # the arguments ethers.js decodes them into under the TypeScript indexer's ABI.
  @fixtures "test/fixtures/recovery/op_mainnet_logs.json" |> File.read!() |> Jason.decode!()

  for %{"expected" => %{"name" => name}} = fixture <- @fixtures do
    @fixture fixture
    test "decodes the recorded #{name} as the TypeScript indexer does" do
      %{"raw" => raw, "expected" => expected} = @fixture

      assert {:ok, %Event{} = event} = Abi.decode_log(raw)
      assert event.name == expected["name"]
      assert event.block_number == expected["blockNumber"]
      assert event.log_index == expected["logIndex"]
      assert normalized(event.args) == normalized_ts(expected["args"])
    end
  end

  defp normalized(args), do: Map.new(args, fn {k, v} -> {Atom.to_string(k), lower(v)} end)

  defp normalized_ts(args) do
    Map.new(args, fn {k, v} -> {Macro.underscore(k), v |> integer() |> lower()} end)
  end

  defp integer(v) do
    case Integer.parse(to_string(v)) do
      {n, ""} -> n
      _ -> v
    end
  end

  defp lower("0x" <> _ = v), do: String.downcase(v)
  defp lower(v), do: v

  test "event_topic gives the filter topic of an event" do
    %{"raw" => %{"topics" => [topic0 | _]}} =
      Enum.find(@fixtures, &(&1["expected"]["name"] == "SecretAdded"))

    assert Abi.event_topic("SecretAdded") == topic0
  end

  test "an unknown or broken log is an error, not a crash" do
    [%{"raw" => raw} | _] = @fixtures

    assert {:error, :unknown_event} =
             Abi.decode_log(%{raw | "topics" => ["0x" <> String.duplicate("00", 32)]})

    assert {:error, :unknown_event} = Abi.decode_log(%{raw | "topics" => []})
    assert {:error, :malformed} = Abi.decode_log(%{raw | "data" => "0x01"})
    assert {:error, :malformed} = Abi.decode_log(%{raw | "topics" => Enum.take(raw["topics"], 1)})
    assert {:error, :malformed} = Abi.decode_log(Map.delete(raw, "data"))
    assert {:error, :malformed} = Abi.decode_log(Map.delete(raw, "topics"))
    assert {:error, :malformed} = Abi.decode_log(nil)
  end

  for {reason, byte} <- [{"not UTF-8", 0xFF}, {"with a NUL byte", 0}] do
    @byte byte
    test "a log whose label is #{reason} is malformed" do
      %{"raw" => raw, "expected" => %{"args" => %{"label" => <<_, rest::binary>> = label}}} =
        Enum.find(@fixtures, &(&1["expected"]["name"] == "SecretAdded"))

      data =
        raw["data"] |> Codec.unhex() |> :binary.replace(label, <<@byte, rest::binary>>)

      assert {:ok, %Event{args: %{label: ^label}}} = Abi.decode_log(raw)
      assert {:error, :malformed} = Abi.decode_log(%{raw | "data" => Codec.hex(data)})
    end
  end

  test "an array longer than its data is malformed, not allocated" do
    result = Codec.hex(<<32::256, 0xFFFFFFFFFF::256>>)

    assert {:error, :malformed} = Abi.decode_result(:secret_recovery, "getSecretIds", 1, result)
  end

  test "an integer its type cannot hold is not encoded" do
    assert_raise ArgumentError, fn -> Codec.encode([{:uint, 256}], [-1]) end
    assert_raise ArgumentError, fn -> Codec.encode([{:uint, 8}], [256]) end
    assert_raise ArgumentError, fn -> Codec.encode([{:int, 8}], [128]) end

    assert Codec.encode([{:uint, 8}, {:int, 8}], [255, -128]) == <<255::256, -128::signed-256>>
  end

  test "encodes canDecrypt calldata as ethers.js" do
    assert Abi.encode_call(:secret_recovery, "canDecrypt", [address(0xAA), bytes32(0x11)]) ==
             "0x2c988f5a" <> String.duplicate("0", 62) <> "aa" <> String.duplicate("11", 32)
  end

  test "decodes canDecrypt and roundState results" do
    assert {:ok, true} = Abi.decode_result(:secret_recovery, "canDecrypt", 2, word(1))
    assert {:ok, 3} = Abi.decode_result(:secret_recovery, "roundState", 1, word(3))
    assert {:ok, :window} = Abi.round_state(3)
    assert {:error, :unknown_round_state} = Abi.round_state(5)
    assert {:error, :unknown_round_state} = Abi.round_state(-1)
    assert {:error, :malformed} = Abi.decode_result(:secret_recovery, "canDecrypt", 2, "0x")
  end

  test "decodes getSecret into a map by output name" do
    owner = address(0xBEEF)
    recipient = address(0)

    uint = {:uint, 256}
    types = [:address, :bool, :string, uint, uint, uint, uint, :bool, :address, uint, uint]
    values = [owner, false, "wallet", 2, 86_400, 604_800, 1, true, recipient, 0, 3]
    data = types |> Codec.encode(values) |> Codec.hex()

    assert {:ok, secret} = Abi.decode_result(:secret_recovery, "getSecret", 1, data)

    assert %{
             owner: ^owner,
             label: "wallet",
             recovery_window: 604_800,
             recovery_active: true,
             version: 3
           } =
             secret
  end

  defp address(n),
    do: "0x" <> (n |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(40, "0"))

  defp bytes32(byte), do: "0x" <> String.duplicate(Base.encode16(<<byte>>, case: :lower), 32)
  defp word(n), do: "0x" <> Base.encode16(<<n::256>>, case: :lower)
end
