defmodule CustodianNode.Application do
  @moduledoc """
  The custodian node in its own process, as our servers run it
  (`pq_recovery_services` § Two ways to run): the node, its Postgres
  connection, its key file and its localhost listener, and nothing of chat.

  It refuses to start with distributed Erlang on: nodes that share a cookie
  run any code on each other, which would undo the isolation.
  """

  use Application

  alias CustodianNode.Config
  alias CustodianNode.Repo

  @impl true
  def start(_type, _args) do
    check_not_distributed!()
    config = System.get_env() |> Config.read!()

    [Repo, {CustodianNode.Supervisor, config}]
    |> Supervisor.start_link(strategy: :one_for_one)
  end

  @doc "Raises when this BEAM runs distributed Erlang, as `alive?` tells"
  @spec check_not_distributed!((-> boolean())) :: :ok
  def check_not_distributed!(alive? \\ &Node.alive?/0) do
    if alive?.(),
      do:
        raise("the custodian node must run without distributed Erlang: RELEASE_DISTRIBUTION=none"),
      else: :ok
  end
end
