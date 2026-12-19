defmodule Chat.ReviewBot.Supervisor do
  @moduledoc "Supervises the review bot registry and dynamic worker supervisor."

  use Supervisor

  alias Chat.ReviewBot.Runner

  @repo_poll_ms 2_000

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      {Registry, keys: :unique, name: Chat.ReviewBot.Registry},
      {DynamicSupervisor, name: Chat.ReviewBot.WorkerSupervisor, strategy: :one_for_one},
      {Task, &restore_bots/0},
      Chat.ReviewBot.GcServer
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  # The repo boots in stages, maybe after this supervisor
  defp restore_bots do
    if Chat.Db.repo_ready?() do
      Runner.restore()
    else
      Process.sleep(@repo_poll_ms)
      restore_bots()
    end
  end
end
