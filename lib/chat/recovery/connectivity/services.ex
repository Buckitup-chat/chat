defmodule Chat.Recovery.Connectivity.Services do
  @moduledoc """
  Registered services of the connectivity switch (`Chat.Recovery.Connectivity`)
  and their start and stop.

  Each service runs in its own wrapper supervisor, named by its id in a
  `Registry`, under the switch's `DynamicSupervisor`. The wrapper is
  `:temporary`: a service that crashes past its restart intensity stays down
  until the next reconcile (the switch reconciles every minute), so it can
  never take chat down with it.

  A service registered as `:even_offline` runs whenever its condition holds,
  online or not.

  Starts and stops run inside the switch, so a service must start quickly (slow
  work goes to `handle_continue/2`) and must stop within 15 s, after which it
  is killed.
  """

  use Toolbox.OriginLog

  @typedoc "`{id, child_spec_fun, condition_fun}`, and when it runs: `:online` unless given"
  @type service ::
          {atom(), (-> Supervisor.child_spec() | {module(), term()}), (-> boolean())}
          | {atom(), (-> Supervisor.child_spec() | {module(), term()}), (-> boolean()),
             :online | :even_offline}

  @stop_within :timer.seconds(15)

  @doc "Starts the services that should run and stops those that should not"
  def reconcile(names, online?) do
    names.table
    |> :ets.tab2list()
    |> Enum.each(fn {id, child_spec_fun, condition_fun, runs} ->
      wanted? =
        (online? or runs == :even_offline) and match?({:ok, true}, safely(id, condition_fun))

      case {wanted?, running(names, id)} do
        {true, nil} -> start(names, id, child_spec_fun)
        {false, pid} when is_pid(pid) -> stop(names, id, pid)
        _ -> :ok
      end
    end)
  end

  defp start(names, id, child_spec_fun) do
    with {:ok, spec} <- safely(id, child_spec_fun),
         {:ok, _} <- DynamicSupervisor.start_child(names.children, wrapper(names, id, spec)) do
      ["started ", inspect(id)] |> log(:info)
    else
      :error -> :ok
      error -> ["failed to start ", inspect(id), ": ", inspect(error)] |> log(:error)
    end
  end

  defp wrapper(names, id, spec) do
    %{
      id: id,
      start:
        {Supervisor, :start_link,
         [[spec], [strategy: :one_for_one, name: {:via, Registry, {names.registry, id}}]]},
      type: :supervisor,
      restart: :temporary,
      shutdown: @stop_within
    }
  end

  defp stop(names, id, pid) do
    DynamicSupervisor.terminate_child(names.children, pid)
    ["stopped ", inspect(id)] |> log(:info)
  end

  @doc "Process names derived from the switch's name"
  def names(name) do
    %{
      server: name,
      supervisor: Module.concat(name, Supervisor),
      table: Module.concat(name, Registrations),
      registry: Module.concat(name, Registry),
      children: Module.concat(name, Children)
    }
  end

  def create_table(names),
    do: :ets.new(names.table, [:named_table, :public, :set, read_concurrency: true])

  def register(names, id, child_spec_fun, condition_fun, runs \\ :online) do
    names.table
    |> :ets.insert({id, child_spec_fun, condition_fun, runs})
  end

  @spec register_all(map(), [service()]) :: :ok
  def register_all(names, services) do
    services
    |> Enum.each(fn
      {id, child_spec_fun, condition_fun} ->
        register(names, id, child_spec_fun, condition_fun)

      {id, child_spec_fun, condition_fun, runs} ->
        register(names, id, child_spec_fun, condition_fun, runs)
    end)
  end

  # Registry drops a stopped wrapper asynchronously: a dead pid is not running
  def running(names, id) do
    case Registry.lookup(names.registry, id) do
      [{pid, _}] -> if Process.alive?(pid), do: pid
      [] -> nil
    end
  end

  # A registration is foreign code: a raise, exit or throw in it must not crash
  # the switch, which would run it again on every restart
  defp safely(id, fun) do
    {:ok, fun.()}
  rescue
    e ->
      ["registration ", inspect(id), " raised: ", Exception.message(e)] |> log(:error)
      :error
  catch
    kind, reason ->
      ["registration ", inspect(id), " ", inspect(kind), ": ", inspect(reason)] |> log(:error)
      :error
  end
end
