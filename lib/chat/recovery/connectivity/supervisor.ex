defmodule Chat.Recovery.Connectivity.Supervisor do
  @moduledoc """
  Tree of the connectivity switch: the service registry, the `DynamicSupervisor`
  the services run under, and `Chat.Recovery.Connectivity` itself.

  The registrations table is owned by this supervisor, so a crash of the switch
  keeps them. `:rest_for_one`: a restarted switch reconciles the services again.
  """

  use Supervisor

  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Connectivity.Services

  def start_link(opts \\ []) do
    names = opts |> Keyword.get(:name, Connectivity) |> Services.names()

    Supervisor.start_link(__MODULE__, opts, name: names.supervisor)
  end

  @impl true
  def init(opts) do
    names = opts |> Keyword.get(:name, Connectivity) |> Services.names()
    Services.create_table(names)

    [
      {Registry, keys: :unique, name: names.registry},
      {DynamicSupervisor, name: names.children, strategy: :one_for_one},
      {Connectivity, opts}
    ]
    |> Supervisor.init(strategy: :rest_for_one)
  end
end
