defmodule Chat.Recovery.Node.Witness.Watcher do
  @moduledoc """
  Has the connectivity switch start or stop the node and its tunnels as the
  owner vouches for the KeyWitnessBot or revokes it (`Chat.Recovery.Node.Witness`).

  Checks when it starts, after a vouch for the bot is written
  (`Chat.Data.VouchToken.Changes`, those close together once), after a switch of the
  Default unit, whose vouches it goes by, and every 5 min, for a change nobody was
  told of. When the database gives no answer, as at boot, it asks again every 5 s
  until it does.

  A service of the switch that runs offline too, so the last answer is never one
  from before the device lost the internet.
  """

  use GenServer

  alias Chat.Data.VouchToken.Changes
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Node.Witness
  alias Chat.Storage.Default

  @defaults [
    debounce: 200,
    recheck_every: :timer.minutes(5),
    retry_after: :timer.seconds(5),
    switch: Connectivity
  ]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    :ok = Changes.subscribe(KeyWitnessBot.user_hash())
    :ok = Default.subscribe()
    state = @defaults |> Keyword.merge(opts) |> Map.new() |> Map.put(:scheduled, false)
    schedule_periodic(state)

    {:ok, state, {:continue, :check}}
  end

  @impl true
  def handle_continue(:check, state), do: {:noreply, check(state)}

  @impl true
  def handle_info(message, state) do
    case message do
      {:vouch_written, _subject} ->
        {:noreply, schedule(state, state.debounce)}

      {:default_switched, _unit} ->
        {:noreply, check(state)}

      :check ->
        {:noreply, check(%{state | scheduled: false})}

      :periodic_check ->
        schedule_periodic(state)
        {:noreply, check(state)}

      _ ->
        {:noreply, state}
    end
  end

  defp check(state) do
    case Witness.refresh() do
      :unknown ->
        schedule(state, state.retry_after)

      _known ->
        Connectivity.reconcile(state.switch)
        state
    end
  end

  defp schedule(%{scheduled: true} = state, _delay), do: state

  defp schedule(state, delay) do
    Process.send_after(self(), :check, delay)

    %{state | scheduled: true}
  end

  defp schedule_periodic(state),
    do: Process.send_after(self(), :periodic_check, state.recheck_every)
end
