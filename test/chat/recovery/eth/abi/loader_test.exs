defmodule Chat.Recovery.Eth.Abi.LoaderTest do
  use ExUnit.Case, async: true

  alias Chat.Recovery.Eth.Abi.Loader

  @moduletag :tmp_dir

  test "a same-arity overload of a read function is refused", %{tmp_dir: dir} do
    contracts = [
      c: abi_file(dir, [view("getSecret", ["uint256"]), view("getSecret", ["bytes32"])])
    ]

    assert_raise ArgumentError, ~r/ambiguous read function/, fn -> Loader.functions(contracts) end
  end

  test "overloads of different arity are both kept", %{tmp_dir: dir} do
    contracts = [
      c: abi_file(dir, [view("nonces", ["address"]), view("nonces", ["address", "uint256"])])
    ]

    assert [{:c, "nonces", 1}, {:c, "nonces", 2}] =
             contracts |> Loader.functions() |> Enum.map(fn {key, _} -> key end) |> Enum.sort()
  end

  test "an event shared by contracts is listed once", %{tmp_dir: dir} do
    shared = event("NonceInvalidated", [{"owner", "address"}])

    contracts = [
      a: abi_file(dir, [shared], "a.json"),
      b: abi_file(dir, [shared], "b.json")
    ]

    assert [{_topic, %{name: "NonceInvalidated"}}] = Loader.events(contracts)
  end

  test "two events with one name but different inputs are refused", %{tmp_dir: dir} do
    contracts = [
      c:
        abi_file(dir, [event("Changed", [{"a", "uint256"}]), event("Changed", [{"a", "address"}])])
    ]

    assert_raise ArgumentError, ~r/ambiguous event name/, fn -> Loader.events(contracts) end
  end

  defp abi_file(dir, entries, name \\ "abi.json") do
    dir |> Path.join(name) |> tap(&File.write!(&1, Jason.encode!(entries)))
  end

  defp view(name, types) do
    %{
      "type" => "function",
      "name" => name,
      "stateMutability" => "view",
      "inputs" => Enum.map(types, &%{"name" => "", "type" => &1}),
      "outputs" => [%{"name" => "", "type" => "uint256"}]
    }
  end

  defp event(name, inputs) do
    %{
      "type" => "event",
      "name" => name,
      "inputs" =>
        Enum.map(inputs, fn {n, t} -> %{"name" => n, "type" => t, "indexed" => false} end)
    }
  end
end
