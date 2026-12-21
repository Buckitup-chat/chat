defmodule Custodian.Remote do
  @moduledoc """
  `Custodian.call/2` of chat as `proxy`: the node runs in its own release and
  answers on localhost (`Custodian.Listener`). Only HTTP: no distributed Erlang
  connects the two (`pq_recovery_services` § Two ways to run).

  A node that does not answer, or answers what this code does not know, is
  `{:error, :not_running, :unreachable}`.
  """

  use Toolbox.OriginLog

  alias Chat.Recovery.Config

  # A release reads the chain, which answers in up to 10 s per read
  @timeout :timer.seconds(30)
  @kinds ["not_running", "refused"]

  @doc "Runs `op` on the node in its own process"
  @spec call(Custodian.op(), map(), keyword()) :: Custodian.result()
  def call(op, args, opts \\ []) do
    [
      url: Config.node_url() <> "/call",
      json: %{op: op, args: args},
      retry: false,
      redirect: false,
      receive_timeout: @timeout
    ]
    |> Keyword.merge(opts)
    |> Req.post()
    |> case do
      {:ok, %Req.Response{status: 200, body: body}} -> decode(body)
      other -> unreachable(op, other)
    end
  end

  defp decode(body) do
    case body do
      %{"ok" => %{} = answer} -> {:ok, answer}
      %{"error" => kind, "reason" => reason} when kind in @kinds -> error(kind, reason)
      _ -> unreachable(:decode, body)
    end
  end

  # A reason this code has no atom for: a node of a newer version
  defp error(kind, reason) do
    {:error, String.to_existing_atom(kind), String.to_existing_atom(reason)}
  rescue
    ArgumentError -> unreachable(:decode, reason)
  end

  defp unreachable(op, why) do
    ["node in its own process did not answer ", inspect(op), ": ", inspect(why)] |> log(:warning)

    {:error, :not_running, :unreachable}
  end
end
