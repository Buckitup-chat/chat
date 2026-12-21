defmodule Custodian.ChainTest do
  @moduledoc "Not async: the config is one per VM."

  use ExUnit.Case, async: false

  import Chat.Test.RecoveryNodeFixtures, only: [allow_node: 1]

  alias Custodian.Chain

  setup :allow_node

  test "a read gives up before chat's proxy or a gateway gives up on the node" do
    test = self()

    adapter = fn request ->
      send(
        test,
        {:timeouts, request.options.connect_options[:timeout], request.options.receive_timeout}
      )

      {request, %Req.TransportError{reason: :timeout}}
    end

    assert {:error, :unreachable} =
             Chain.owner("0x" <> String.duplicate("ab", 32), adapter: adapter)

    assert_received {:timeouts, 2_000, 4_000}
  end
end
