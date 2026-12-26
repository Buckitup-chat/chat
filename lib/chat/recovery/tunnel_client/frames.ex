defmodule Chat.Recovery.TunnelClient.Frames do
  @moduledoc """
  What the device sends over a gateway tunnel (`pq_recovery_node_gateway`
  § Registration, § Forwarding): its registration, and its answer to each
  forwarded request.

  A forwarded request is served as the node's own route would serve it
  (`ChatWeb.Recovery.NodeController`): the same op of `Chat.Recovery.Node.call/2`, the
  path and query parameters over the body's, and the status from
  `Custodian.Answer`. Only the node's public routes are served; anything else,
  the endorsement routes included, answers `404` whatever the gateway sent.

  Every request gets an answer: one that fails here answers `500`, so the
  client does not wait for the gateway's `504`.
  """

  use Toolbox.OriginLog

  alias Chat.Recovery.Gateway.Registration
  alias Custodian.Answer
  alias Plug.Conn.Query

  @type call :: (Custodian.op(), map() -> term())
  @type answer :: %{req_id: term(), status: 100..599, body: map()}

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
  @spec answer(map(), call()) :: answer()
  def answer(%{"req_id" => req_id} = frame, call) do
    {status, body} = serve(frame, call)

    %{req_id: req_id, status: status, body: body}
  end

  @doc "`answer/2` as JSON, or a `500` when the node's answer does not encode"
  @spec answer_json(map(), call()) :: String.t()
  def answer_json(frame, call) do
    answer = answer(frame, call)

    case Jason.encode(answer) do
      {:ok, json} ->
        json

      {:error, error} ->
        {status, body} = failed(error.__struct__)
        Jason.encode!(%{answer | status: status, body: body})
    end
  end

  @doc "The answer to `frame` while the device serves as many requests as it takes"
  @spec busy(map()) :: answer()
  def busy(%{"req_id" => req_id}), do: %{req_id: req_id, status: 429, body: %{error: "busy"}}

  defp serve(frame, call) do
    case route(frame) do
      {:ok, op, args} -> op |> call.(args) |> Answer.to_http()
      :not_found -> {404, %{error: "not_found"}}
    end
  rescue
    Plug.Conn.InvalidQueryError -> {400, %{error: "malformed"}}
    error -> failed(error.__struct__)
  catch
    # A `GenServer.call` timeout is an exit
    kind, _reason -> failed(kind)
  end

  # Named by its kind only: a message or a reason may hold the request's share
  defp failed(kind) do
    ["a forwarded request failed: ", inspect(kind)] |> log(:error)

    {500, %{error: "internal"}}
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
