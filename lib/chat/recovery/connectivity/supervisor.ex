defmodule Chat.Recovery.Connectivity.Supervisor do
  @moduledoc """
  Tree of the connectivity switch: the service registry, the `DynamicSupervisor`
  the services run under, and `Chat.Recovery.Connectivity` itself.

  The registrations table is owned by this supervisor, so a crash of the switch
  keeps them. `:rest_for_one`: a restarted switch reconciles the services again.

  `services:` is the static list of `{id, child_spec_fun, condition_fun}`, with
  `:even_offline` as a fourth element for one that does not wait for the
  internet (`t:Chat.Recovery.Connectivity.Services.service/0`). It is put into
  the table on every start, so a restart of the whole tree keeps them too.
  Registrations made later with `Chat.Recovery.Connectivity.register/4` do not
  survive that.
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
    {services, opts} = Keyword.pop(opts, :services, [])
    names = opts |> Keyword.get(:name, Connectivity) |> Services.names()
    Services.create_table(names)
    Services.register_all(names, services)

    [
      {Registry, keys: :unique, name: names.registry},
      {DynamicSupervisor, name: names.children, strategy: :one_for_one},
      {Connectivity, opts}
    ]
    |> Supervisor.init(strategy: :rest_for_one)
  end
end
