defmodule Custodian.Test.Chain do
  @moduledoc """
  The chain's RPC in tests: a `Req.Test` stub under this module's name. Pass
  `rpc_opts/0` to what reads it.
  """

  def rpc_opts, do: [plug: {Req.Test, __MODULE__}]

  @doc "`answer` maps a decoded JSON-RPC request to the `result` or `error` of its response"
  def stub_answers(answer) do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      Req.Test.json(conn, body |> Jason.decode!() |> answer.())
    end)
  end
end
