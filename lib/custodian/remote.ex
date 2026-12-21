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
  alias Custodian.Answer

  # Above what a deposit's three chain reads take at worst, 18 s
  # (`Custodian.Chain`): the node says itself that the chain does not answer
  @timeout :timer.seconds(30)

  @not_running [
    :disabled,
    :offline,
    :not_endorsed,
    :store_unusable,
    :starting,
    :chain_unreachable,
    :store_unavailable
  ]
  # Each `{kind, reason}` of an error, by the strings the node answers it with
  @errors for {kind, reasons} <- [not_running: @not_running, refused: Answer.refusals()],
              reason <- reasons,
              into: %{},
              do: {{Atom.to_string(kind), Atom.to_string(reason)}, {kind, reason}}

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
      %{"ok" => %{} = answer} ->
        {:ok, answer}

      %{"error" => kind, "reason" => reason} when is_map_key(@errors, {kind, reason}) ->
        {kind, reason} = Map.fetch!(@errors, {kind, reason})
        {:error, kind, reason}

      # Also a reason of a newer node
      _ ->
        unreachable(:decode, body)
    end
  end

  defp unreachable(op, why) do
    ["node in its own process did not answer ", inspect(op), ": ", inspect(why)] |> log(:warning)

    {:error, :not_running, :unreachable}
  end
end
