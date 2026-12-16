defmodule Custodian do
  @moduledoc """
  The one way from chat to the custodian node (`pq_recovery_services`
  § The facade). Nothing else in chat calls the node's modules to serve a
  request.

  Here the node runs in the chat VM and `call/2` is a function call. For a node
  in its own process it becomes an HTTP call to the node's localhost listener,
  so `args` and answers are plain JSON data: no pids, structs or functions.
  """

  alias Chat.Recovery.Connectivity
  alias Custodian.Api

  @type op :: :health | :info | :deposit | :release | :holding
  @type reason :: :not_endorsed | :offline

  @doc """
  Runs `op` on the node.

  With no node running the answer is `{:error, :not_running, reason}`:
  `:offline` while this device has no internet, else `:not_endorsed`.
  """
  @spec call(op(), map()) ::
          {:ok, map()} | {:error, :not_running, reason()} | {:error, :not_implemented}
  def call(op, args \\ %{}) do
    case Api.identity() do
      {:ok, identity} -> Api.handle(op, args, identity)
      :error -> {:error, :not_running, not_running_reason()}
    end
  end

  defp not_running_reason, do: if(online?(), do: :not_endorsed, else: :offline)

  # While the switch itself is down or restarting, no service runs
  defp online? do
    Connectivity.online?()
  catch
    :exit, _ -> false
  end
end
