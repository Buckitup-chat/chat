defmodule Custodian.RemoteTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Custodian.Remote

  test "decodes the node's answers" do
    assert {:ok, %{"nodeId" => "n_1"}} == call_answering(200, %{ok: %{nodeId: "n_1"}})

    assert {:error, :not_running, :not_endorsed} ==
             call_answering(200, %{error: "not_running", reason: "not_endorsed"})

    assert {:error, :refused, :not_held} ==
             call_answering(200, %{error: "refused", reason: "not_held"})
  end

  test "what it does not know is an unreachable node" do
    for {status, body} <- [
          {200, %{error: "refused", reason: "a_reason_of_a_newer_node"}},
          # An atom of this VM, and no reason
          {200, %{error: "refused", reason: "timeout"}},
          {200, %{error: "refused", reason: %{code: 1}}},
          # Of the other kind
          {200, %{error: "refused", reason: "not_endorsed"}},
          {200, %{error: "crashed", reason: "not_held"}},
          {200, %{ok: "not a map"}},
          {400, %{error: "malformed"}}
        ] do
      capture_log(fn ->
        assert {:error, :not_running, :unreachable} == call_answering(status, body)
      end)
    end
  end

  defp call_answering(status, body) do
    Remote.call("http://127.0.0.1:4401", :health, %{},
      plug: fn conn -> conn |> Plug.Conn.put_status(status) |> Req.Test.json(body) end
    )
  end
end
