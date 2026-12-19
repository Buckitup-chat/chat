defmodule Chat.Recovery.Gateway.TunnelTest do
  @moduledoc """
  Drives the `WebSock` callbacks as the server would, in the test process.
  Not async: the registry is one per VM.
  """

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryGatewayFixtures
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0]

  alias Chat.Recovery.Gateway.Tunnel
  alias Chat.Recovery.Gateway.Tunnels

  @idle 50

  setup do
    start_supervised!({Tunnels, max_per_operator: 1})
    key = node_key()
    operator = create_account()

    %{key: key, operator: operator, descriptor: gateway_descriptor(key, operator)}
  end

  test "sends a challenge on connect", _ctx do
    {_state, %{"challenge" => "0x" <> hex}} = connect()

    assert {:ok, <<_::binary-32>>} = Base.decode16(hex, case: :lower)
  end

  test "registers a node that proves its key, and maps its id to the socket", ctx do
    state = register(ctx.key, ctx.descriptor)

    assert state.node_id == ctx.key.id
    assert Tunnels.lookup(ctx.key.id) == self()
  end

  test "refuses with a reason and closes", ctx do
    {state, _challenge} = connect()
    wrong_proof = tunnel_proof(ctx.key, :crypto.strong_rand_bytes(32))

    assert {:stop, :normal, {1008, "bad_signature"}, {:text, json}, _state} =
             send_frame(state, %{descriptor: ctx.descriptor, sig: wrong_proof})

    assert Jason.decode!(json) == %{"error" => "bad_signature"}
    assert Tunnels.lookup(ctx.key.id) == nil
  end

  test "refuses a node over the operator's limit", ctx do
    register(ctx.key, ctx.descriptor)

    second = node_key()
    {state, %{"challenge" => challenge}} = connect()
    proof = tunnel_proof(second, decode(challenge))

    assert {:stop, :normal, {1008, "limit"}, _frame, _state} =
             send_frame(state, %{descriptor: gateway_descriptor(second, ctx.operator), sig: proof})
  end

  test "refuses frames that are not a registration", _ctx do
    {state, _challenge} = connect()

    for frame <- [
          {"not json", opcode: :text},
          {~S({"hello":1}), opcode: :text},
          {<<1>>, opcode: :binary}
        ] do
      assert {:stop, :normal, {1008, "malformed"}, _frame, _state} =
               Tunnel.handle_in(frame, state)
    end
  end

  test "a newer registration for the same id closes the older socket", ctx do
    test = self()

    older =
      spawn(fn ->
        state = register(ctx.key, ctx.descriptor)
        send(test, :older_registered)

        receive do
          :tunnel_replaced -> send(test, {:older, Tunnel.handle_info(:tunnel_replaced, state)})
        end
      end)

    assert_receive :older_registered
    assert Tunnels.lookup(ctx.key.id) == older

    register(ctx.key, ctx.descriptor)
    assert Tunnels.lookup(ctx.key.id) == self()
    assert_receive {:older, {:stop, :normal, {1000, "replaced"}, _state}}
  end

  test "a new descriptor without this gateway closes the tunnel", ctx do
    state = register(ctx.key, ctx.descriptor)

    assert {:push, {:text, ~S({"ok":true})}, state} =
             send_frame(state, %{descriptor: ctx.descriptor})

    direct = gateway_descriptor(ctx.key, ctx.operator, ["https://node.example/recovery/node"])

    assert {:stop, :normal, {1008, "not_in_urls"}, _frame, _state} =
             send_frame(state, %{descriptor: direct})
  end

  test "a silent tunnel closes after the idle timeout, a ping keeps it", _ctx do
    {state, _challenge} = connect()
    assert_receive :idle_check, @idle * 2

    Process.sleep(div(@idle, 2))
    {:ok, state} = Tunnel.handle_control({"", opcode: :ping}, state)
    Process.sleep(div(@idle, 2))
    assert {:ok, state} = Tunnel.handle_info(:idle_check, state)

    Process.sleep(@idle)
    assert {:stop, :normal, {1000, "idle"}, _state} = Tunnel.handle_info(:idle_check, state)
  end

  test "a registered tunnel closes when the gateway stops", ctx do
    state = register(ctx.key, ctx.descriptor)
    stop_supervised!(Tunnels)

    assert_receive {:DOWN, _ref, :process, _, _} = down
    assert {:stop, :normal, {1001, "gateway stopped"}, _state} = Tunnel.handle_info(down, state)
  end

  defp connect do
    {:push, {:text, json}, state} =
      Tunnel.init(%{host: gateway_host(), policy: :open, idle_timeout: @idle})

    {state, Jason.decode!(json)}
  end

  defp register(key, descriptor) do
    {state, %{"challenge" => challenge}} = connect()
    proof = tunnel_proof(key, decode(challenge))

    {:push, {:text, ~S({"ok":true})}, state} =
      send_frame(state, %{descriptor: descriptor, sig: proof})

    state
  end

  defp send_frame(state, message),
    do: Tunnel.handle_in({Jason.encode!(message), opcode: :text}, state)

  defp decode("0x" <> hex), do: Base.decode16!(hex, case: :lower)
end
