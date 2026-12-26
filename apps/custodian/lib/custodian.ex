defmodule Custodian do
  @moduledoc """
  The custodian node (`pq_recovery_services`): keeps shares of recovery secrets
  and releases them to whom the chain allows. `call/2` is the one way to it.

  A library: the application that runs it says at boot what it runs on
  (`Custodian.Host`), and keeps `Custodian.Runner` running while an endorsement
  is in force (`Custodian.Endorsement.in_force?/0`).

  `args` and answers of `call/2` are plain JSON data, no pids, structs or
  functions, so that HTTP can stand between the caller and the node: one in its
  own process answers through `Custodian.Listener`, and `Custodian.Remote` calls it.
  """

  alias Custodian.Api
  alias Custodian.Deposit
  alias Custodian.Endorsement
  alias Custodian.Host
  alias Custodian.Release

  @type op :: :health | :info | :deposit | :release | :holding | :draft | :endorse
  @type reason ::
          :disabled
          | :offline
          | :not_endorsed
          | :store_unusable
          | :starting
          | :unreachable
          | Release.unavailable()
  @type result ::
          {:ok, map()}
          | {:error, :not_running, reason()}
          | {:error, :refused, Endorsement.refusal() | Deposit.refusal() | Release.refusal()}

  @doc """
  Runs `op` on the node.

  With no node running the answer is `{:error, :not_running, reason}`:
  - `:disabled`: the configuration does not let this host run a node;
  - `:offline`: the host has no internet;
  - `:not_endorsed`: the owner has not endorsed the node;
  - `:store_unusable`: its store has a format this code cannot use, or shares
    made for a key the node no longer has. It stays down until the node starts
    anew;
  - `:starting`: it is endorsed and online, and not up yet, for example while
    the migrations of its store have not run;
  - `:unreachable`: the node's own process does not answer (`Custodian.Remote`).

  A running node answers the same way when it cannot answer a deposit, a
  release or a holding check now: `:chain_unreachable` or `:store_unavailable`
  (a stopped Postgres or a full disk). Its refusals are
  `Custodian.Deposit.refusal/0` and `Custodian.Release.refusal/0`.

  `:draft` and `:endorse` need no running node: they are how one comes to run.
  They answer `:store_unusable` or `:store_unavailable` too, when the node may
  not make its key (`Custodian.KeyStore.CubDb`).
  `:info` of a node that only lacks its endorsement answers the descriptor
  without signatures, and the reason in it.
  """
  @spec call(op(), map()) :: result()
  def call(op, args \\ %{}) do
    case op do
      :draft -> draft()
      :endorse -> endorse(args)
      _ -> call_node(op, args)
    end
  end

  defp draft do
    with {:error, reason} <- Endorsement.draft(), do: {:error, :not_running, reason}
  end

  defp endorse(args) do
    case Endorsement.accept(args) do
      :ok ->
        Host.endorsed()
        {:ok, %{status: "endorsed"}}

      {:error, reason} when reason in [:disabled, :store_unusable, :store_unavailable] ->
        {:error, :not_running, reason}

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
    case Endorsement.descriptor() do
      {:ok, descriptor} -> {:ok, Map.put(descriptor, :reason, :not_endorsed)}
      {:error, reason} -> {:error, :not_running, reason}
    end
  end

  defp answer_not_running(_op, reason), do: {:error, :not_running, reason}

  defp not_running_reason do
    cond do
      not Endorsement.allowed?() -> :disabled
      not Host.online?() -> :offline
      not Endorsement.in_force?() -> :not_endorsed
      Api.store_unusable?() -> :store_unusable
      true -> :starting
    end
  end
end
