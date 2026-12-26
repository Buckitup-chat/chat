defmodule Chat.Test.RecoveryTunnelDevice do
  @moduledoc """
  A device behind a gateway tunnel, in tests: a process that runs the
  gateway's `Chat.Recovery.Gateway.Tunnel` callbacks as the WebSocket server
  would, and answers each forwarded frame as the device would.

  Linked to the test process and started from it, so it shares the test's
  sandbox and stubs through `$callers`.
  """

  import Chat.Test.RecoveryGatewayFixtures

  alias Chat.Recovery.Gateway.Tunnel

  @doc """
  Registers the node `key`, endorsed by `operator`, and serves its tunnel
  until it closes. Each forwarded frame goes to `answer`, which returns
  `{status, body}` or `:silent`. Returns the process once registered.
  """
  def start_device(key, operator, answer) do
    test = self()

    {:ok, device} =
      Task.start_link(fn ->
        state = register(key, gateway_descriptor(key, operator))
        send(test, {:device_registered, self()})
        serve(state, answer)
      end)

    receive do
      {:device_registered, ^device} -> device
    after
      5_000 -> raise "the device did not register"
    end
  end

  @doc "Answers a frame as the node's own routes would, through the endpoint"
  def node_routes(frame) do
    method = frame["method"] |> String.downcase() |> String.to_existing_atom()
    path = "/recovery/node" <> frame["path"] <> query(frame["query"])

    conn =
      Phoenix.ConnTest.dispatch(
        Phoenix.ConnTest.build_conn(),
        ChatWeb.Endpoint,
        method,
        path,
        frame["body"]
      )

    {conn.status, Jason.decode!(conn.resp_body)}
  end

  defp register(key, descriptor) do
    {:push, {:text, json}, state} =
      Tunnel.init(%{
        address: {127, 0, 0, 1},
        host: gateway_host(),
        policy: :open,
        idle_timeout: :timer.minutes(1),
        registration_timeout: :timer.seconds(10)
      })

    "0x" <> hex = json |> Jason.decode!() |> Map.fetch!("challenge")
    proof = tunnel_proof(key, Base.decode16!(hex, case: :lower))
    registration = Jason.encode!(%{descriptor: descriptor, sig: proof})

    {:push, {:text, ~S({"ok":true})}, state} =
      Tunnel.handle_in({registration, opcode: :text}, state)

    state
  end

  defp serve(state, answer) do
    receive do
      message ->
        case Tunnel.handle_info(message, state) do
          {:push, {:text, json}, state} ->
            state |> reply(Jason.decode!(json), answer) |> serve(answer)

          {:ok, state} ->
            serve(state, answer)

          {:stop, _reason, _close, _state} ->
            :ok
        end
    end
  end

  defp reply(state, frame, answer) do
    case answer.(frame) do
      :silent ->
        state

      {status, body} ->
        message = Jason.encode!(%{req_id: frame["req_id"], status: status, body: body})
        {:ok, state} = Tunnel.handle_in({message, opcode: :text}, state)
        state
    end
  end

  defp query(""), do: ""
  defp query(query), do: "?" <> query
end
