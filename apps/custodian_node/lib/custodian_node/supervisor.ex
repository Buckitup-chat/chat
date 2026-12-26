defmodule CustodianNode.Supervisor do
  @moduledoc """
  The host of the node (`Custodian.Host`): its key store, the node once its
  owner has endorsed it, and the listener chat calls.

  A server is online for as long as it runs, so the endorsement alone decides:
  with none in force the runner's start is `:ignore`, and a new one starts it.
  """

  use Supervisor

  alias Custodian.Endorsement
  alias Custodian.Host
  alias Custodian.KeyStore.CubDb
  alias Custodian.Listener
  alias Custodian.Runner
  alias CustodianNode.Config
  alias CustodianNode.Repo

  @doc "Starts the tree on a config as `CustodianNode.Config.read!/1` returns it"
  @spec start_link(Config.t()) :: Supervisor.on_start()
  def start_link(config), do: Supervisor.start_link(__MODULE__, config, name: __MODULE__)

  @impl true
  def init(config) do
    Host.setup(
      repo: fn -> Repo end,
      key_store: CubDb,
      deployment: fn -> config.deployment end,
      owner: fn -> %{user_hash: config.owner} end,
      on_endorsed: &start_node/0
    )

    [
      {CubDb, data_dir: config.dir},
      %{id: Runner, start: {__MODULE__, :start_endorsed, []}},
      {Listener, port: config.port}
    ]
    |> Supervisor.init(strategy: :one_for_one)
  end

  @doc false
  def start_endorsed do
    if Endorsement.in_force?(), do: Runner.start_link([]), else: :ignore
  end

  # A node that runs already stays as it is
  defp start_node, do: Supervisor.restart_child(__MODULE__, Runner)
end
