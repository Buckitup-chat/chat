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
  alias Chat.Recovery.TunnelClients
  alias Custodian.Api
  alias Custodian.Deposit
  alias Custodian.Endorsement
  alias Custodian.Release
  alias Custodian.Runner

  @type op :: :health | :info | :deposit | :release | :holding | :draft | :endorse
  @type reason ::
          :disabled
          | :offline
          | :not_endorsed
          | :store_unusable
          | :starting
          | Release.unavailable()

  @doc """
  Runs `op` on the node.

  With no node running the answer is `{:error, :not_running, reason}`:
  - `:disabled`: the configuration does not let this host run a node;
  - `:offline`: this device has no internet;
  - `:not_endorsed`: the owner has not endorsed the node;
  - `:store_unusable`: its store has a format this code cannot use. It stays
    down until the node starts anew;
  - `:starting`: it is endorsed and online, and not up yet, for example while
    the migrations of its store have not run.

  A running node answers the same way when it cannot answer a deposit, a
  release or a holding check now: `:chain_unreachable` or `:store_unavailable`
  (a stopped Postgres or a full disk). Its refusals are
  `Custodian.Deposit.refusal/0` and `Custodian.Release.refusal/0`.

  `:draft` and `:endorse` need no running node: they are how one comes to run.
  `:info` of a node that only lacks its endorsement answers the descriptor
  without signatures, and the reason in it.
  """
  @spec call(op(), map()) ::
          {:ok, map()}
          | {:error, :not_running, reason()}
          | {:error, :refused, Endorsement.refusal() | Deposit.refusal() | Release.refusal()}
  def call(op, args \\ %{}) do
    case op do
      :draft -> draft()
      :endorse -> endorse(args)
      _ -> call_node(op, args)
    end
  end

  defp draft do
    with {:error, :disabled} <- Endorsement.draft(), do: {:error, :not_running, :disabled}
  end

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
