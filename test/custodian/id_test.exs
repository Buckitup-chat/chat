defmodule Custodian.IdTest do
  use ExUnit.Case, async: true

  alias Custodian.Id

  doctest Id

  @vectors "test/fixtures/recovery/node_key_vectors.json" |> File.read!() |> Jason.decode!()
  @public_key @vectors["public_key"] |> Base.decode16!(case: :lower)

  test "matches the SDK's id of the same public key" do
    assert @vectors["id"] == Id.from_pubkey(@public_key)
  end

  test "refuses a public key that is not compressed" do
    uncompressed =
      @public_key |> Curvy.Key.from_pubkey() |> Curvy.Key.to_pubkey(compressed: false)

    assert_raise FunctionClauseError, fn -> Id.from_pubkey(uncompressed) end
  end
end
