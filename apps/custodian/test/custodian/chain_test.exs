defmodule Custodian.ChainTest do
  use Custodian.Test.DataCase, async: false

  alias Custodian.Chain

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
