defmodule ChatWeb.Recovery.ViaNodeControllerTest do
  @moduledoc """
  A client reaches a running node through the gateway: the device answers each
  forwarded frame through the node's own routes. Not async: the gateway and the
  node are one per VM.
  """

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryDepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Chat.Test.RecoveryGatewayFixtures
  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryReleaseFixtures
  import Chat.Test.RecoveryTunnelDevice
  import ExUnit.CaptureLog

  alias Chat.Recovery.Gateway
  alias Chat.Test.RecoveryChain

  setup :allow_node

  setup do
    Application.put_env(:chat, Custodian.Chain, rpc_opts: RecoveryChain.rpc_opts())
    on_exit(fn -> Application.delete_env(:chat, Custodian.Chain) end)
    start_supervised!(Custodian.Supervisor)
    await_node()

    put_gateway_config(host: gateway_host())
    start_supervised!(Gateway)

    # The tunnel's key is the test's own: the gateway checks it, not the node.
    # The device logs nothing, so a captured log is the gateway's.
    key = node_key()

    start_device(key, create_account(), fn frame ->
      Logger.put_process_level(self(), :none)
      node_routes(frame)
    end)

    %{via: "/recovery/via/#{key.id}"}
  end

  test "deposit, holding check and release work through the gateway", %{conn: conn, via: via} do
    owner = wallet()
    id = secret_id()

    stub_secret(owner: owner)

    assert %{"ok" => true, "staged" => false} =
             conn |> post(via <> "/shares", deposit_request(owner, id)) |> json_response(200)

    assert %{"version" => 1} == conn |> get(via <> "/shares/#{id}") |> json_response(200)

    stub_contract(can_decrypt: true)

    assert %{"share_ecies" => share_ecies} =
             conn
             |> post(via <> "/shares/#{id}/release", release_request(owner, id))
             |> json_response(200)

    assert {:ok, "the-share"} = open_release(share_ecies, owner)
  end

  test "the node's refusals come through with their status", %{conn: conn, via: via} do
    assert %{"error" => "not_held"} ==
             conn |> get(via <> "/shares/#{secret_id()}") |> json_response(404)

    assert %{"error" => "malformed"} == conn |> get(via <> "/shares/0x01") |> json_response(400)
  end

  test "the gateway's log holds the node called, not the share", %{conn: conn, via: via} do
    owner = wallet()
    id = secret_id()
    stub_secret(owner: owner)
    request = deposit_request(owner, id)

    log =
      with_debug_log(fn ->
        conn |> post(via <> "/shares", request) |> json_response(200)
      end)

    assert log =~ "Recovery gateway: POST n_"
    refute log =~ request["share_ecies"]
    refute log =~ "the-share"
  end

  defp with_debug_log(fun) do
    level = Logger.level()
    Logger.configure(level: :debug)

    try do
      capture_log([level: :debug], fun)
    after
      Logger.configure(level: level)
    end
  end
end
