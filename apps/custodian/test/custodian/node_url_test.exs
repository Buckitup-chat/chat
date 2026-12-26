defmodule Custodian.NodeUrlTest do
  use ExUnit.Case, async: true

  alias Custodian.NodeUrl

  doctest NodeUrl, only: [gateway?: 1]

  @id "n_c280c859d50f88e0ae61b80b84122e46"
  @other_id "n_00000000000000000000000000000000"

  test "accepts the node's own URL and a gateway's with the node's id" do
    for url <- [
          "https://node.example/recovery/node",
          "https://node.example:8443/recovery/node",
          "https://node.example/behind-proxy/recovery/node",
          "https://xn--80ak6aa92e.example/recovery/node",
          "https://gateway.example/recovery/via/#{@id}",
          "https://gateway.example/behind-proxy/recovery/via/#{@id}"
        ] do
      assert :ok == NodeUrl.check(url, @id)
    end
  end

  test "refuses a gateway URL of another node" do
    for id <- [@other_id, String.upcase(@id), @id <> "0"] do
      url = "https://gateway.example/recovery/via/#{id}"
      assert {:error, :foreign_gateway} == NodeUrl.check(url, @id)
    end
  end

  test "refuses what is not a canonical public https URL of a node" do
    for url <- [
          "",
          "http://node.example/recovery/node",
          "HTTPS://node.example/recovery/node",
          "https://Node.example/recovery/node",
          "https://node.example:443/recovery/node",
          "https://node.example:70000/recovery/node",
          "https://user@node.example/recovery/node",
          "https://node.example/recovery/node/",
          "https://node.example/recovery/node?a=1",
          "https://node.example/recovery/node#a",
          "https://node.example/a/../recovery/node",
          "https://node.example/recovery/nod%65",
          "https://node.example//recovery/node",
          "https://node.example/recovery/node\n",
          "https://node.example/recovery/node https://evil.example/recovery/node",
          "https://node.example",
          "https://gateway.example/recovery/via/#{@id}/node",
          "https://gateway.example/Recovery/Via/#{@other_id}",
          "https://gateway.example/recovery/via/#{@other_id}/recovery/node",
          "https://gateway.example/recovery/via/#{@id}/recovery/node",
          "https://gateway.example/recovery/via/recovery/node",
          "https://gateway.example/recovery/via/#{@other_id}/recovery/via/#{@id}",
          "https://localhost/recovery/node",
          "https://buckitup.local/recovery/node",
          "https://192.168.0.2/recovery/node",
          "https://[::1]/recovery/node"
        ] do
      assert {:error, :invalid_url} == NodeUrl.check(url, @id), "accepted #{inspect(url)}"
    end
  end

  test "offers the own URL first, then gateways, without what is not public" do
    peers = ["https://b.example:443", "https://a.example:8443", "http://10.0.0.2:4444"]

    assert [
             "https://node.example/recovery/node",
             "https://a.example:8443/recovery/via/#{@id}",
             "https://b.example/recovery/via/#{@id}"
           ] == NodeUrl.candidates("https://node.example", peers, @id)

    assert [] == NodeUrl.candidates(nil, ["http://localhost:4444"], @id)
    assert [] == NodeUrl.candidates("http://localhost:4002", [], @id)
  end
end
