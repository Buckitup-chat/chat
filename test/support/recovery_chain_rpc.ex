defmodule Chat.Test.RecoveryChainRpc do
  @moduledoc """
  The RPC of the chain in `Chat.Test.RecoveryReadApiFixtures` over HTTP, as far
  as `getShare` goes.
  """

  use Plug.Router

  alias Chat.Test.RecoveryReadApiFixtures

  plug(Plug.Parsers, parsers: [:json], json_decoder: Jason)
  plug(:match)
  plug(:dispatch)

  post "/" do
    %{"method" => "eth_call", "params" => [%{"data" => data}, "latest"]} = conn.body_params

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, data |> get_share() |> Jason.encode!())
  end

  defp get_share(data) do
    RecoveryReadApiFixtures.recorded()["get_share"]
    |> Enum.find(&(&1["request"] == data))
    |> case do
      %{"result" => result} -> %{result: result}
      # The contract's `SecretDoesNotExist()`
      nil -> %{error: %{code: 3, message: "execution reverted", data: "0x9a117e98"}}
    end
  end
end
