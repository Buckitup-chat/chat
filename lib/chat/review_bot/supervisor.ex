defmodule Chat.ReviewBot.Supervisor do
  @moduledoc """
  Supervises the review bot registry, the dynamic worker supervisor and the
  `Restorer` that keeps the kept bots running. `:rest_for_one`: a crash of the
  registry or the worker supervisor restarts the `Restorer`, which starts the bots again.
  """

  use Supervisor

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(init_arg) do
    children = [
      {Registry, keys: :unique, name: Chat.ReviewBot.Registry},
      {DynamicSupervisor, name: Chat.ReviewBot.WorkerSupervisor, strategy: :one_for_one},
      {Chat.ReviewBot.Restorer, Keyword.get(List.wrap(init_arg), :restorer, [])},
      Chat.ReviewBot.GcServer
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
