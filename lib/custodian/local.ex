defmodule Custodian.Local do
  @moduledoc """
  The node's side of `Custodian.call/2`: runs an operation in this VM. In the
  chat-VM mode `Custodian.call/2` calls it, in the own-process mode the node's
  localhost listener does (`Custodian.Listener`).

  `:draft` answers without the URL candidates: they come from chat's peers and
  endpoint, so `Custodian.call/2` adds them.
  """

  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.TunnelClients
  alias Custodian.Api
  alias Custodian.Endorsement
  alias Custodian.Runner

  @doc "Runs `op` on the node in this VM, see `Custodian.call/2`"
  @spec call(Custodian.op(), map()) :: Custodian.result()
  def call(op, args) do
    case op do
      :draft -> draft()
      :endorse -> endorse(args)
      _ -> call_node(op, args)
    end
  end

  defp draft do
    with {:error, :disabled} <- Endorsement.draft(), do: {:error, :not_running, :disabled}
  end

  # In the own-process mode no tunnel runs: the refresh is a cast that goes nowhere
  defp endorse(args) do
    case Endorsement.accept(args) do
      :ok ->
        Runner.reconcile()
        TunnelClients.refresh()
        {:ok, %{status: "endorsed"}}

      {:error, :disabled} ->
        {:error, :not_running, :disabled}

      {:error, refusal} ->
        {:error, :refused, refusal}
    end
  end

  defp call_node(op, args) do
    case Api.identity() do
      {:ok, identity} -> Api.handle(op, args, identity)
      :error -> answer_not_running(op, not_running_reason())
    end
  end

  defp answer_not_running(:info, :not_endorsed) do
    with {:ok, descriptor} <- Endorsement.descriptor(),
         do: {:ok, Map.put(descriptor, :reason, :not_endorsed)}
  end

  defp answer_not_running(_op, reason), do: {:error, :not_running, reason}

  defp not_running_reason do
    cond do
      not Endorsement.allowed?() -> :disabled
      not online?() -> :offline
      not Endorsement.in_force?() -> :not_endorsed
      Api.store_unusable?() -> :store_unusable
      true -> :starting
    end
  end

  # While the switch itself is down or restarting, no service runs
  defp online? do
    Connectivity.online?()
  catch
    :exit, _ -> false
  end
end
