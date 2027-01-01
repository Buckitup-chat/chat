defmodule Chat.Recovery.GatewayTest do
  @moduledoc "Not async: the gateway and its config are one per VM."

  use ExUnit.Case, async: false

  import Chat.Test.RecoveryGatewayFixtures, only: [put_gateway_config: 1]

  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Gateway.RateLimiter
  alias Chat.Recovery.Gateway.Tunnels

  doctest Gateway, only: [address_key: 1]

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

  describe "address_key/1" do
    test "counts an IPv6 address by its /64" do
      assert Gateway.address_key({0x2001, 0xDB8, 0, 1, 0, 0, 0, 1}) ==
               Gateway.address_key({0x2001, 0xDB8, 0, 1, 0xFFFF, 1, 2, 3})

      refute Gateway.address_key({0x2001, 0xDB8, 0, 1, 0, 0, 0, 1}) ==
               Gateway.address_key({0x2001, 0xDB8, 0, 2, 0, 0, 0, 1})
    end
  end

  describe "start" do
    test "takes the configured host" do
      put_gateway_config(host: "gw.example:8443")
      start_supervised!(Gateway)

      assert Gateway.host() == "gw.example:8443"
    end

    test "passes the configured limits to the registry" do
      put_gateway_config(host: "gw.example", max_per_address: 3)
      start_supervised!(Gateway)

      assert %{max_per_address: 3, max_total: 1_000} = :sys.get_state(Tunnels)
    end

    test "fails without a host when the endpoint URL is plain http" do
      put_gateway_config([])

      assert {:error, {{%ArgumentError{}, _stack}, _child}} = start_supervised(Gateway)
    end

    test "comes after the endpoint's, whose URL names the host" do
      assert start_order(Chat.Supervisor, [ChatWeb.Endpoint, Connectivity.Supervisor]) ==
               [ChatWeb.Endpoint, Connectivity.Supervisor]
    end

    test "starts the request limiter before the registry `running?/0` looks at" do
      put_gateway_config(host: "gw.example")
      start_supervised!(Gateway)

      assert start_order(Gateway, [Tunnels, RateLimiter]) == [RateLimiter, Tunnels]
    end
  end

  # which_children/1 lists the last started child first
  defp start_order(supervisor, ids) do
    supervisor
    |> Supervisor.which_children()
    |> Enum.map(fn {id, _pid, _type, _modules} -> id end)
    |> Enum.filter(&(&1 in ids))
    |> Enum.reverse()
  end
end
