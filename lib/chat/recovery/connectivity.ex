defmodule Chat.Recovery.Connectivity do
  @moduledoc """
  One switch for the recovery services on a device
  (`pq_recovery_services` § On a device: started by connectivity).

  Follows the platform's `{:platform_response, {:internet, bool}}` on
  `"platform->chat"`, debounced: online once the signal stayed up
  `online_after` ms (10 s), offline once it stayed down `offline_after` ms
  (30 s). At start it asks the platform (`:internet_state`) every
  `ask_every` ms until it answers. Each change is broadcast as
  `{:recovery_connectivity, online?}` on `topic/1`.

  Services registered with `register/4` run while online and their condition
  holds. A condition that changes while online takes effect on `reconcile/1`.

  On a server (`:host` target or `always_online: true`) it is online from boot
  and ignores the signal. Only the platform signal changes the state: an RPC
  error never counts as offline.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Connectivity.Services
  alias Phoenix.PubSub

  @incoming_topic Application.compile_env!(:chat, :topic_from_platform)
  @outgoing_topic Application.compile_env!(:chat, :topic_to_platform)

  @defaults [
    online_after: :timer.seconds(10),
    offline_after: :timer.seconds(30),
    ask_every: :timer.seconds(5),
    always_online: Mix.target() == :host
  ]

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, Keyword.put(opts, :name, name), name: name)
  end

  def online?(server \\ __MODULE__), do: GenServer.call(server, :online?)

  @doc """
  Registers a service: `child_spec_fun` returns its child spec, `condition_fun`
  says whether it may run. Both run in the switch, so they must not call it.
  """
  def register(id, child_spec_fun, condition_fun, server \\ __MODULE__) do
    server
    |> Services.names()
    |> Services.register(id, child_spec_fun, condition_fun)

    reconcile(server)
  end

  @doc "Re-checks every registration's condition against the current state"
  def reconcile(server \\ __MODULE__), do: GenServer.call(server, :reconcile)

  def topic(server \\ __MODULE__), do: "recovery_connectivity:" <> inspect(server)

  @impl true
  def init(opts) do
    config = @defaults |> Keyword.merge(Application.get_env(:chat, __MODULE__, []))
    opts = config |> Keyword.merge(opts) |> Map.new()

    state = %{
      opts: opts,
      names: Services.names(opts.name),
      online: false,
      pending: nil,
      answered: false
    }

    if opts.always_online do
      {:ok, %{state | online: true}, {:continue, :settled}}
    else
      PubSub.subscribe(Chat.PubSub, @incoming_topic)
      {:ok, state, {:continue, :ask}}
    end
  end

  @impl true
  def handle_continue(step, state) do
    case step do
      :settled ->
        Services.reconcile(state.names, state.online)

        PubSub.broadcast(
          Chat.PubSub,
          topic(state.opts.name),
          {:recovery_connectivity, state.online}
        )

        ["online: ", inspect(state.online)] |> log(:info)

      :ask ->
        # Stops what a previous incarnation of the switch left running
        Services.reconcile(state.names, false)
        ask_platform(state)
    end

    {:noreply, state}
  end

  @impl true
  def handle_call(:online?, _from, state), do: {:reply, state.online, state}

  def handle_call(:reconcile, _from, state) do
    Services.reconcile(state.names, state.online)
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(message, state) do
    case message do
      {:platform_response, {:internet, up?}} when is_boolean(up?) ->
        state |> Map.put(:answered, true) |> debounce(up?) |> noreply()

      {:settle, up?, ref} when state.pending == {up?, ref} ->
        {:noreply, %{state | online: up?, pending: nil}, {:continue, :settled}}

      :ask when not state.answered ->
        state |> ask_platform() |> noreply()

      _ ->
        noreply(state)
    end
  end

  defp debounce(state, up?) do
    case state do
      %{online: ^up?} -> state |> cancel_pending()
      %{pending: {^up?, _}} -> state
      _ -> state |> cancel_pending() |> schedule_settle(up?)
    end
  end

  defp schedule_settle(state, up?) do
    ref = make_ref()
    delay = if up?, do: state.opts.online_after, else: state.opts.offline_after
    Process.send_after(self(), {:settle, up?, ref}, delay)

    %{state | pending: {up?, ref}}
  end

  # A stale {:settle, _, ref} still in the mailbox no longer matches `pending`
  defp cancel_pending(state), do: %{state | pending: nil}

  defp ask_platform(state) do
    PubSub.broadcast(Chat.PubSub, @outgoing_topic, :internet_state)
    Process.send_after(self(), :ask, state.opts.ask_every)

    state
  end

  defp noreply(state), do: {:noreply, state}
end
