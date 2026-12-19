defmodule Chat.Recovery.TunnelClient.Frames do
  @moduledoc """
  What the device sends over a gateway tunnel (`pq_recovery_node_gateway`
  § Registration, § Forwarding): its registration, and its answer to each
  forwarded request.

  A forwarded request is served as the node's own route would serve it
  (`ChatWeb.Recovery.NodeController`): the same op of `Custodian.call/2`, the
  path and query parameters over the body's, and the status from
  `Custodian.Answer`. Only the node's public routes are served; anything else,
  the endorsement routes included, answers `404` whatever the gateway sent.
  """

  alias Chat.Recovery.Gateway.Registration
  alias Custodian.Answer
  alias Plug.Conn.Query

  @type call :: (Custodian.op(), map() -> term())

  @doc """
  The registration at the gateway `host`: the `descriptor` and the node key's
  proof over `host` and `challenge`, signed by `sign`
  """
  @spec registration(map(), binary(), String.t(), (binary() -> binary())) :: map()
  def registration(descriptor, challenge, host, sign) do
    proof = host |> Registration.proof_bytes(challenge) |> sign.()

    %{descriptor: descriptor, sig: "0x" <> Base.encode16(proof, case: :lower)}
  end

  @doc "The answer to the forwarded request `frame`, served by `call`"
  @spec answer(map(), call()) :: %{req_id: term(), status: 100..599, body: map()}
  def answer(%{"req_id" => req_id} = frame, call) do
    {status, body} =
      case route(frame) do
        {:ok, op, args} -> op |> call.(args) |> Answer.to_http()
        :not_found -> {404, %{error: "not_found"}}
      end

    %{req_id: req_id, status: status, body: body}
  end

  defp route(%{"method" => method, "path" => path} = frame) when is_binary(path) do
    params = frame |> Map.get("query") |> query() |> Map.merge(body(frame["body"]))

    case {method, String.split(path, "/", trim: true)} do
      {"GET", ["health"]} -> {:ok, :health, %{}}
      {"GET", ["info"]} -> {:ok, :info, %{}}
      {"POST", ["shares"]} -> {:ok, :deposit, params}
      {"GET", ["shares", id]} -> {:ok, :holding, Map.put(params, "id", id)}
      {"POST", ["shares", id, "release"]} -> {:ok, :release, Map.put(params, "id", id)}
      _ -> :not_found
    end
  end

  defp route(_frame), do: :not_found

  defp query(query) when is_binary(query), do: Query.decode(query)
  defp query(_none), do: %{}

  defp body(%{} = body), do: body
  defp body(_none), do: %{}
end
