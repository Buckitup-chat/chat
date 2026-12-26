defmodule Chat.Test.RecoveryTunnelHelpers do
  @moduledoc """
  A node's tunnels (`Chat.Recovery.TunnelClients`) against fake gateways
  (`Chat.Test.RecoveryFakeGateway`) on local ports, for the device's tests.
  """

  import Chat.Test.RecoveryFakeGateway
  import Chat.Test.RecoveryGatewayFixtures
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0]

  alias Chat.Recovery.Gateway
  alias Chat.Recovery.TunnelClients

  @doc "The context of a test of `module`: a tree name, a node and the gateways' ports"
  def tunnel_context(module) do
    name = Module.concat(module, "T#{System.unique_integer([:positive])}")

    %{name: name, key: node_key(), operator: create_account(), ports: :ets.new(:ports, [:public])}
  end

  @doc "Serves the gateway `host` where the tunnels of `ctx` dial it. Returns its port"
  def serve(ctx, host, opts \\ []) do
    port = start_gateway(host, opts)
    :ets.insert(ctx.ports, {host, port})
    port
  end

  @doc """
  Starts the tunnels to `hosts`. Returns an agent holding the descriptor, so a
  test can endorse anew
  """
  def start_tunnels(ctx, hosts, opts \\ []) do
    # Supervised before the tunnels, so it stops after them
    descriptor =
      {Agent, fn -> descriptor(ctx, hosts) end}
      |> Supervisor.child_spec(id: make_ref())
      |> ExUnit.Callbacks.start_supervised!()

    opts =
      [
        name: ctx.name,
        descriptor: fn -> Agent.get(descriptor, & &1) end,
        sign: node_signer(ctx.key),
        call: fn _op, _args -> {:ok, %{}} end,
        dial: fn %URI{host: host} -> {:http, "127.0.0.1", port(ctx, host)} end,
        retry_after: 20,
        max_backoff: 100
      ]
      |> Keyword.merge(opts)

    ExUnit.Callbacks.start_supervised!({TunnelClients, opts})
    descriptor
  end

  @doc "Endorses the node anew, with `hosts` for its gateways"
  def endorse(ctx, descriptor, hosts) do
    Agent.update(descriptor, fn _ -> descriptor(ctx, hosts) end)
    TunnelClients.refresh(ctx.name)
  end

  defp descriptor(ctx, hosts),
    do: node_descriptor(ctx.key, ctx.operator, Enum.map(hosts, &via(ctx, &1)))

  @doc "The node's URL through the gateway `host`"
  def via(ctx, host), do: Gateway.via_url(host, ctx.key.id)

  defp port(ctx, host), do: ctx.ports |> :ets.lookup(host) |> then(fn [{^host, port}] -> port end)

  @doc "The state of the tunnel to `host`"
  def state_of(ctx, host), do: ctx.name |> TunnelClients.states() |> Map.get(via(ctx, host))

  @doc "Whether the tunnel to `host` is registered at its gateway"
  def connected?(ctx, host), do: match?(%{state: :connected}, state_of(ctx, host))

  @doc "Forwards `frame` over the newest unread connection of the gateway `host`"
  def forward(host, frame) do
    socket =
      receive do
        {:gateway_connected, ^host, socket} -> socket
      after
        0 -> raise "no tunnel at #{host}"
      end

    send(socket, {:forward, frame})
  end
end
