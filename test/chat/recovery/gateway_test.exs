defmodule Chat.Recovery.GatewayTest do
  @moduledoc "Not async: the gateway and its config are one per VM."

  use ExUnit.Case, async: false

  import Chat.Test.RecoveryGatewayFixtures, only: [put_gateway_config: 1]

  alias Chat.Recovery.Gateway

  describe "endpoint_host/1" do
    test "is the https host, with its port unless 443" do
      assert Gateway.endpoint_host(URI.parse("https://gw.example")) == "gw.example"
      assert Gateway.endpoint_host(URI.parse("https://gw.example:443")) == "gw.example"
      assert Gateway.endpoint_host(URI.parse("https://gw.example:8443")) == "gw.example:8443"
    end

    test "raises for an endpoint that is not https" do
      assert_raise ArgumentError, ~r/host:/, fn ->
        Gateway.endpoint_host(URI.parse("http://gw.example"))
      end
    end
  end

  describe "start" do
    test "takes the configured host" do
      put_gateway_config(host: "gw.example:8443")
      start_supervised!(Gateway)

      assert Gateway.host() == "gw.example:8443"
    end

    test "fails without a host when the endpoint URL is plain http" do
      put_gateway_config([])

      assert {:error, {{%ArgumentError{}, _stack}, _child}} = start_supervised(Gateway)
    end
  end
end
