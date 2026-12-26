defmodule Custodian.ListenerTest do
  @moduledoc "A node behind its listener, called over HTTP. Not async: the node is one per VM."

  use Custodian.Test.DataCase, async: false

  import Custodian.Test.NodeFixtures, only: [await_node: 0]
  import ExUnit.CaptureLog

  alias Custodian.KeyStore
  alias Custodian.Listener
  alias Custodian.Remote

  setup do
    start_supervised!({Listener, port: 0})

    %{url: "http://127.0.0.1:#{Listener.port()}"}
  end

  test "answers what the node does", %{url: url} do
    assert {:error, :not_running, :not_endorsed} == Remote.call(url, :health, %{})

    start_supervised!(Custodian.Supervisor)
    await_node()
    id = KeyStore.id()

    assert {:ok, %{"nodeId" => ^id, "secrets" => 0}} = Remote.call(url, :health, %{})
    assert {:error, :refused, :malformed} == Remote.call(url, :holding, %{"id" => "0x01"})
  end

  test "refuses what is not an operation", %{url: url} do
    for body <- [%{op: "drop", args: %{}}, %{op: "health"}, %{op: "health", args: []}] do
      assert %{status: 400} = Req.post!(url <> "/call", json: body, retry: false)
    end

    assert %{status: 404} = Req.get!(url, retry: false)
  end

  test "listens on localhost only" do
    assert {{127, 0, 0, 1}, _port} = :ranch.get_addr(Listener)
  end

  test "one that is down is unreachable", %{url: url} do
    stop_supervised!(Listener)

    assert capture_log(fn ->
             assert {:error, :not_running, :unreachable} == Remote.call(url, :health, %{})
           end) =~ "did not answer :health"
  end
end
