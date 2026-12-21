defmodule Custodian.OwnProcess do
  @moduledoc """
  The tree of the node's own release (`RECOVERY_NODE_MODE=process`,
  `pq_recovery_services` § Two ways to run): `Chat.Application` starts it in
  place of chat's tree, so this BEAM runs the node and nothing of chat.

  - `Chat.Repo` connects with this release's `DATABASE_URL`: the node's own
    Postgres role (`Custodian.Store.Isolation`).
  - The key store is a CubDB file in `RECOVERY_NODE_DIR`.
  - The node starts once endorsed, by its own connectivity switch, always
    online on a server.
  - Chat reaches it over HTTP on localhost only (`Custodian.Listener`).

  It refuses to start with distributed Erlang on: nodes that share a cookie
  run any code on each other, which would undo the isolation.
  """

  use Supervisor

  alias Chat.Recovery.Config
  alias Chat.Recovery.Connectivity
  alias Custodian.KeyStore
  alias Custodian.Listener
  alias Custodian.Runner

  def start_link(opts \\ []) do
    check_not_distributed!()

    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Raises when this BEAM runs distributed Erlang, as `alive?` tells"
  @spec check_not_distributed!((-> boolean())) :: :ok
  def check_not_distributed!(alive? \\ &Node.alive?/0) do
    if alive?.(),
      do:
        raise("the custodian node must run without distributed Erlang: RELEASE_DISTRIBUTION=none"),
      else: :ok
  end

  @impl true
  def init(_opts) do
    [
      {Phoenix.PubSub, name: Chat.PubSub},
      Chat.Repo,
      {KeyStore.CubDb, data_dir: Config.node_dir()},
      {Connectivity.Supervisor, services: [Runner.service()]},
      {Listener, port: Config.node_port()}
    ]
    |> Supervisor.init(strategy: :one_for_one)
  end
end
