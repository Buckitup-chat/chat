defmodule Custodian do
  @moduledoc """
  The one way from chat to the custodian node (`pq_recovery_services`
  § The facade). Nothing else in chat calls the node's modules to serve a
  request.

  In the chat-VM mode `call/2` is a function call (`Custodian.Local`). On a
  server chat runs as `proxy` and the node in its own release: `call/2` is an
  HTTP call to the node's localhost listener (`Custodian.Remote`), so `args`
  and answers are plain JSON data: no pids, structs or functions.
  """

  alias Chat.NetworkSynchronization
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Recovery.Config
  alias Custodian.Deposit
  alias Custodian.Endorsement
  alias Custodian.Local
  alias Custodian.NodeUrl
  alias Custodian.Owner
  alias Custodian.Release
  alias Custodian.Remote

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
  - `:offline`: this device has no internet;
  - `:not_endorsed`: the owner has not endorsed the node;
  - `:store_unusable`: its store has a format this code cannot use. It stays
    down until the node starts anew;
  - `:starting`: it is endorsed and online, and not up yet, for example while
    the migrations of its store have not run;
  - `:unreachable`: the node's own process does not answer on localhost.

  A running node answers the same way when it cannot answer a deposit, a
  release or a holding check now: `:chain_unreachable` or `:store_unavailable`
  (a stopped Postgres or a full disk). Its refusals are
  `Custodian.Deposit.refusal/0` and `Custodian.Release.refusal/0`.

  `:draft` and `:endorse` need no running node: they are how one comes to run.
  `:info` of a node that only lacks its endorsement answers the descriptor
  without signatures, and the reason in it.
  """
  @spec call(op(), map()) :: result()
  def call(op, args \\ %{}), do: op |> run(args) |> with_candidates(op)

  defp run(op, args) do
    case Config.node_mode() do
      :proxy -> Remote.call(op, proxied(op, args))
      _ -> Local.call(op, args)
    end
  end

  # The node in its own process cannot read chat's records: chat names the
  # owner, and only a node that pinned none takes it (`Custodian.Owner`).
  # A posted owner is overwritten, so a client cannot name one.
  defp proxied(:endorse, args),
    do: Map.put(args, "owner", Owner.to_posted(OwnerBootstrap.owner()))

  defp proxied(_op, args), do: args

  defp with_candidates({:ok, draft}, :draft) do
    candidates =
      NodeUrl.candidates(own_base(), NetworkSynchronization.list_electric_peers(), node_id(draft))

    {:ok, Map.put(draft, :url_candidates, candidates)}
  end

  defp with_candidates(result, _op), do: result

  # A remote answer has string keys
  defp node_id(%{id: id}), do: id
  defp node_id(%{"id" => id}), do: id

  # A device serves under a name that is not public
  if Mix.target() == :host do
    defp own_base, do: ChatWeb.Endpoint.url()
  else
    defp own_base, do: nil
  end
end
